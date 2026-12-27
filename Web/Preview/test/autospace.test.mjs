// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 预览判断哪几处加中西文间距、加多少，和系统给编辑区排的比。答案见 scripts/gen-autospace-table.mjs；画出来对不对在 verify.mjs 第 2f 节。
import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import { gapsIn } from '../src/autospace.mjs';

const sentences = JSON.parse(fs.readFileSync(new URL('autospace.json', import.meta.url), 'utf8'));
const sizes = { 'autospace-gap': 125, 'autospace-gap date': 40 };

test('哪几处加、加多少，和编辑区一样', () => {
  assert.ok(sentences.length > 100);
  for (const [text, expected] of sentences) {
    assert.deepEqual(gapsIn(text).filter(({ gap }) => gap).map(({ at, gap }) => [at, sizes[gap]]), expected, text);
  }
});
