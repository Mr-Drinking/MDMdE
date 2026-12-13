// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 用 markdown-it（CommonMark 0.31 兼容）实际渲染一批「定界符 + 选区 + 定界符」的组合，
// 把「是否真的变成了强调」记下来，作为 MarkdownCore 里定界规则的对照答案。
// 用法：node scripts/gen-emphasis-fixtures.mjs   （依赖 spikes/02-preview-web 里装好的 markdown-it）
import { createRequire } from 'node:module';
import fs from 'node:fs';

const require = createRequire(new URL('../spikes/02-preview-web/package.json', import.meta.url));
const MarkdownIt = require('markdown-it');
const md = new MarkdownIt('commonmark').enable('strikethrough');

const befores = ['', '这是', 'This is ', '他说：', '（', 'a', '价格', '第 1 条 '];
const inners = ['重点', '“重点”', '重点。', '（重点）', 'bold', '"bold"', 'bold.', '重 点', '！', '￥100', 'A→B'];
const afters = ['', '后文', ' after', '。', '，后文', 'b', '）', '\n下一行'];
const markers = { '**': 'strong', '*': 'em', '~~': 's' };

const cases = [];
for (const [marker, tag] of Object.entries(markers)) {
  for (const before of befores) for (const inner of inners) for (const after of afters) {
    const html = md.render(before + marker + inner + marker + after);
    const expected = html.includes(`<${tag}>${md.utils.escapeHtml(inner)}</${tag}>`);
    cases.push({ marker, before, inner, after, expected });
  }
}
const out = new URL('../Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/emphasis-cases.json', import.meta.url);
fs.writeFileSync(out, JSON.stringify(cases, null, 0).replace(/\},\{/g, '},\n{'));
const ok = cases.filter((c) => c.expected).length;
console.log(`${cases.length} 个用例，其中 ${ok} 个能渲染成强调，${cases.length - ok} 个会失效`);
