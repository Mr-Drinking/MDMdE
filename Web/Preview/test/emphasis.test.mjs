// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 预览里哪些 `*`、`_`、`~` 生效、哪些 `www.` 是网址，要和 GitHub 一样。答案是 scripts/gen-github-fixtures.mjs 向 GitHub 取回来的，
// 编辑区用同一份（GitHubEmphasisTests、EmphasisRulesTests、InlineParserTests）。升级 markdown-it 后这里失败，先看 src/emphasis.mjs 还起不起作用。
import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import { inlineFlags, styled, wwwLinks } from '../../../scripts/gen-github-fixtures.mjs';
import { createMarkdown } from '../src/markdown.mjs';

const md = createMarkdown();
const show = (text) => styled(md.render(text)).trimEnd();
const answers = (name) => JSON.parse(fs.readFileSync(
  new URL(`../../../Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/${name}.json`, import.meta.url), 'utf8'));

function check(cases, shown = show) {
  assert.ok(cases.length > 0);
  const wrong = cases.map(([input, expected]) => [input, expected, shown(input)]).filter(([, expected, actual]) => actual !== expected);
  assert.equal(wrong.length, 0, `${cases.length}条里有${wrong.length}条不对：\n${wrong.slice(0, 12)
    .map(([input, expected, actual]) => `${JSON.stringify(input)}\n  应为 ${expected}\n  现在 ${actual}`).join('\n')}`);
}

for (const [group, cases] of Object.entries(answers('styled-cases'))) {
  test(`强调和GitHub一致：${group}`, () => check(cases));
}

test('www.开头的网址和GitHub一致', () => {
  // 第三项是有意和 GitHub 不一样的，原因写在生成脚本里
  check(answers('www-cases').map(([input, github, ours]) => [input, (ours ?? github).join(' | ')]), (text) => wwwLinks(md.render(text)).join(' | '));
});

test('强调和GitHub一致：格式栏的各种组合', () => {
  const styles = { '**': 'strong', '*': 'em', '~~': 'del' };
  check(answers('emphasis-cases').map(({ marker, before, inner, after, github }) => {
    const source = before + marker + inner + marker + after;
    return [source, github ? `${before}[${styles[marker]}:${inner}]${after}` : source];
  }));
});

test('https://开头的网址到哪儿为止', () => {
  const addresses = (text) => [...md.render(text).matchAll(/<a href="([^"]*)"/g)].map(([, href]) => decodeURI(href).replace('%5B', '[').replace('%5D', ']'));
  for (const [text, ...expected] of [
    // 末尾的标记是正文的，露出来的标点也不算
    ['~~见 https://a.com/b.~~', 'https://a.com/b'], ['_见 https://a.com/b._ 乙', 'https://a.com/b'], ['**见 https://a.com/b?** 乙', 'https://a.com/b'],
    ['~https://a.com/b~', 'https://a.com/b'], ['https://a.com/b_c_d', 'https://a.com/b_c_d'], ['https://a.com/~b/', 'https://a.com/~b/'],
    // 到中文标点、全角符号为止
    ['见“https://a.com/b”，后', 'https://a.com/b'], ['https://a.com/b～后', 'https://a.com/b'], ['https://a.com/b[“后”]', 'https://a.com/b'], ['https://a.com/b[1]，后', 'https://a.com/b[1]'],
    // 没有协议的不算；落单的 </a> 不影响后面的
    ['//www.a.com 和 //a.com/b'], ['甲</a> www.a.com https://a.com', 'http://www.a.com', 'https://a.com'],
  ]) assert.deepEqual(addresses(text), expected, text);
});

test('许多个标记、空格凑在一起也不慢', () => {
  for (const text of [('https://a.com/' + '_'.repeat(9900) + 'a ').repeat(100), `^[${'www.a '.repeat(10000)}${' '.repeat(60000)}]`, '[www.a '.repeat(10000), '~a_b*c'.repeat(10000)]) {
    const start = performance.now();
    md.render(text);
    assert.ok(performance.now() - start < 1000, text.slice(0, 30));
  }
});

test('行内样例和GitHub一致', () => {
  for (const { input, ...flags } of answers('inline-cases')) assert.deepEqual({ input, ...inlineFlags(md.render(input)) }, { input, ...flags });
});

test('每个字算标点还是空白，和GitHub一致', () => {
  const { asked, punctuation, whitespace } = answers('punctuation');
  const codePoints = (table) => table.split(' ').flatMap((range) => {
    const [first, last = first] = range.split('-').map((hex) => parseInt(hex, 16));
    return Array.from({ length: last - first + 1 }, (_, i) => first + i);
  });
  const isPunctuation = new Set(codePoints(punctuation));
  const isWhitespace = new Set(codePoints(whitespace));
  // 问法和问 GitHub 时一样
  const isBold = (text) => md.render(text).includes('<strong>');
  const wrong = codePoints(asked).filter((code) => {
    const c = String.fromCodePoint(code);
    return isBold(`字中**${c}中**中`) !== !(isPunctuation.has(code) || isWhitespace.has(code))
      || isBold(`字 **中${c}** 中`) !== !isWhitespace.has(code);
  });
  assert.deepEqual(wrong.map((code) => code.toString(16)), []);
});
