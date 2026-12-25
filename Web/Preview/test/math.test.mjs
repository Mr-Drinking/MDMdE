// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 预览认哪些公式。编辑区照它认，对照用例从这里取（scripts/gen-math-fixtures.mjs、MathParityTests）。
import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import { FIXTURE, mathIn, texts } from '../../../scripts/gen-math-fixtures.mjs';
import { createMarkdown } from '../src/markdown.mjs';

const md = createMarkdown();

test('编辑区用的对照用例和现在的预览一致', () => {
  const saved = JSON.parse(fs.readFileSync(FIXTURE, 'utf8'));
  assert.deepEqual(saved.map(([text]) => text), texts(), '样例换过，重跑 scripts/gen-math-fixtures.mjs');
  for (const [text, ...expected] of saved) assert.deepEqual(mathIn(md, text), expected, JSON.stringify(text));
});

test('收尾后面还有字的，不会吞掉下面的正文', () => {
  for (const [open, close] of [['$$', '$$'], ['\\[', '\\]']]) {
    const [a, b] = [`${open}a${close}`, `${open}b${close}`];
    assert.deepEqual(mathIn(md, `${a} 是甲。\n\n正文\n\n${b}\n`), [[[4, 5]], ['a']]);
    assert.deepEqual(mathIn(md, `${a} 和 ${b}`), [[], ['a', 'b']]);
    assert.deepEqual(mathIn(md, `${open}\na\n${close} 其中\n\n正文\n\n${open}\nb\n${close}\n`), [[[6, 9]], ['a']]);
    // 照常的写法不受影响
    assert.deepEqual(mathIn(md, `甲\n${open}\na\n\nb\n${close}\n乙`), [[[1, 6]], []]);
    assert.deepEqual(mathIn(md, `> ${open}\n> a\n> ${close}\n\n- 甲\n\n  ${open}\n  b\n  ${close}`), [[[0, 3], [6, 9]], []]);
  }
});

test('许多个不收尾、收尾后面有字的，不会越来越慢', () => {
  for (const text of ['\\[a\n'.repeat(20_000), `${'\\[a\n'.repeat(20_000)}\\] 后`, '$$a\n'.repeat(20_000), `${'\\[a\n\n'.repeat(20_000)}\\] 后`,
    '\\begin{align}\n'.repeat(20_000), '\\begin{align}\n\n'.repeat(20_000), '\\begin{align}\n\\begin{cases}\n'.repeat(10_000)]) {
    const start = performance.now();
    md.parse(text, {});
    assert.ok(performance.now() - start < 1500, JSON.stringify(text.slice(0, 12)));
  }
});
