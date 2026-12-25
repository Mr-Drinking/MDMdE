// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 哪些算YAML头。编辑区照同一条规则认，两边由MarkdownCore的BlockParityTests对。
import assert from 'node:assert/strict';
import test from 'node:test';
import { createMarkdown } from '../src/markdown.mjs';

const md = createMarkdown();
/** 头一块是YAML头时是里面的字，不是就是 null；还有后面各块。 */
function read(text) {
  const tokens = md.parse(text, {}).filter((token) => token.map);
  const [first, ...rest] = tokens.map((token) => (token.type === 'front_matter' ? token : token.type));
  return typeof first === 'object' ? [first.meta, first.map[1], rest] : [null, 0, [first, ...rest]];
}

test('收了尾的才是YAML头，后面的正文照常', () => {
  for (const end of ['---', '...', '--- \t']) {
    assert.deepEqual(read(`---\na: 1\n\nb: 2\n${end}\n# 题`), ['a: 1\n\nb: 2', 5, ['heading_open', 'inline']]);
    assert.deepEqual(read(`--- \na: 1\n${end}`), ['a: 1', 3, []]);
  }
  assert.deepEqual(read('---\n---\n字'), ['', 2, ['paragraph_open', 'inline']]);
  assert.deepEqual(read('---\r\na: 1\r\n---\r\n字'), ['a: 1', 3, ['paragraph_open', 'inline']]);
});

test('没有收尾的是分隔线，下面的标题、正文都在', () => {
  assert.deepEqual(read('---'), [null, 0, ['hr']]);
  assert.deepEqual(read('---\n\n# 题\n\n字\n'), [null, 0, ['hr', 'heading_open', 'inline', 'paragraph_open', 'inline']]);
});

test('多了、少了、缩进了，写在别处的都不算', () => {
  for (const text of ['----\na\n----', '--- 甲\n---', ' ---\na\n---', '\n---\na\n---', '- ---\n  a\n  ---', '> ---\n> a\n> ---', '---\na\n ---', '---\na\n----']) {
    assert.equal(read(text)[0], null, JSON.stringify(text));
  }
});
