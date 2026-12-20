// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 用 markdown-it（CommonMark 0.31 + strikethrough + html）生成行内扫描器的黄金对照用例，
// 供 Packages/MarkdownCore 的 InlineParserTests 逐条校验，确保编辑器高亮与 GitHub / 预览保持一致。
// 用法：node scripts/gen-inline-fixtures.mjs
import { createRequire } from 'node:module';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';

const require = createRequire(new URL('../Web/Preview/package.json', import.meta.url));
const MarkdownIt = require('markdown-it');
const md = new MarkdownIt({ html: true, linkify: true }).enable('strikethrough');

const samples = [
  // 基础与嵌套强调
  '中文**加粗**后文',
  '中文*斜体*后文',
  '中文***粗斜体***后文',
  '**外层*内层*外层**',
  '*外层**内层**外层*',
  'Make **bold** and *italic* and ~~strike~~ text',
  '__double underscore__ and _single underscore_',
  // 词内下划线不应生效（CommonMark 规则）
  'foo_bar_baz',
  'foo__bar__baz',
  'variable_name_here',
  '（_中文_）',
  // CJK 标点定界失败与 HTML 强调兜底
  '这是**“重点”**后文',
  '这是*“重点”*后文',
  '这是~~“重点”~~后文',
  '这是 **“重点”** 后文',
  '这是<strong>“重点”</strong>后文',
  '这是<em>“重点”</em>后文',
  '这是<del>“重点”</del>后文',
  '价格**￥100**元',
  // 反斜杠转义与代码段优先
  '\\*不是斜体\\* 但 *这是斜体*',
  '\\**不是粗体\\**',
  '`**不是粗体**` 但 **这是粗体**',
  '``包含 `反引号` 和 *星号*``',
  '`<strong>代码里的标签</strong>`',
  '\\[不是链接\\](docs/a.md)',
  '\\[不是链接\\](https://example.com)',
  // 链接与图片
  '查看 [文档](docs/scope.md) 和 [官网](https://example.com "标题")',
  '带 [**粗体** 与 `代码`](https://example.com) 的链接',
  '维基 [Markdown](https://en.wikipedia.org/wiki/Markdown_(markup)) 链接',
  '图片 ![架构图](assets/arch.png "说明") 正文',
  '自动链接 <https://example.com/a> 与 <user@example.com>',
  // 删除线边界
  '~~有效删除~~',
  '~单波浪不是删除~',
  '~~~三波浪不是删除~~~',
  // Rule of 3
  'a***b***c',
  '***a**b*',
  'a**b*c**d',
  // 多字节代理对（Emoji）
  '😀 **表情后加粗** 🎉 *斜体* 和 `code`',
  // 块前缀里的行内元素
  '## 标题里的 **加粗** 与 `代码`',
  '> 引用里的 *强调* 与 [链接](a.md)',
  '- [x] 任务里的 ~~已完成~~ 与 **重点**',
];

const cases = samples.map((input) => {
  const html = md.render(input);
  const hasStrong = /<(?:strong|b)(?:\s[^>]*)?>/i.test(html);
  const hasEmphasis = /<(?:em|i)(?:\s[^>]*)?>/i.test(html);
  const hasStrike = /<(?:s|del|strike)(?:\s[^>]*)?>/i.test(html);
  const hasCode = /<code>/i.test(html);
  const hasLink = /<a\s+href=/i.test(html);
  const hasImage = /<img\s+src=/i.test(html);
  return { input, hasStrong, hasEmphasis, hasStrike, hasCode, hasLink, hasImage };
});

const out = new URL('../Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/inline-cases.json', import.meta.url);
fs.writeFileSync(out, JSON.stringify(cases, null, 2) + '\n');
console.log(`已生成 ${cases.length} 条行内扫描对照用例 → ${fileURLToPath(out)}`);
