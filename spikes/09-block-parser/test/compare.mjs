// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.

// 拿预览的解析器当答案，逐块比：类型、起止行、段落、标题、代码、表格里的字。
// node test/compare.mjs [篇数] [种子]，先 swift build -c release，并在 Web/Preview 里 npm ci。
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { createMarkdown } from '../../../Web/Preview/src/markdown.mjs';

const here = path.dirname(new URL(import.meta.url).pathname), root = path.join(here, '../../..');
const md = createMarkdown();
const names = {
  front_matter: 'frontMatter', table_open: 'table', tr_open: 'tableRow', code_block: 'codeBlock', fence: 'fence', blockquote_open: 'blockquote',
  math_block: 'math', hr: 'hr', ordered_list_open: 'orderedList', bullet_list_open: 'bulletList', list_item_open: 'listItem',
  footnote_reference_open: 'footnote', reference_definition: 'reference', html_block: 'html', paragraph_open: 'paragraph',
};
function expected(source) {
  const src = source.replace(/\r\n?/g, '\n').replace(/\0/g, '\uFFFD'), tokens = [];
  md.block.parse(src, md, {}, tokens);
  return tokens.flatMap((t, i) => {
    const name = t.type === 'heading_open' ? t.tag : names[t.type];
    if (!name) return [];
    let text = '';
    if (t.type === 'heading_open' || t.type === 'paragraph_open') text = tokens[i + 1].content;
    if (t.type === 'fence' || t.type === 'code_block') text = t.content.replace(/\n$/, '');
    if (t.type === 'tr_open') {
      const cells = [];
      for (let j = i + 1; tokens[j].type !== 'tr_close'; j++) if (tokens[j].type === 'inline') cells.push(tokens[j].content);
      text = cells.join('\u0001');
    }
    // 脚注的开头没有记行号
    return [`${name} ${t.map ? t.map.join('-') : '?'} ${text}`];
  });
}
function actual(texts) {
  return JSON.parse(execFileSync(path.join(here, '../.build/release/blocks'), { input: JSON.stringify(texts), maxBuffer: 1 << 30 }))
    .map((blocks) => blocks.map((b) => b.replace(/^footnote \S+/, 'footnote ?')));
}

const [count = 100000, seed = 1] = process.argv.slice(2).map(Number);
let state = seed;
const random = (n) => { state = (state + 0x6D2B79F5) | 0; let t = Math.imul(state ^ (state >>> 15), 1 | state); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) % n; };
const pick = (list) => list[random(list.length)];
const starts = ['', '', '', ' ', '  ', '   ', '    ', '     ', '\t', '> ', '>', '>\t', '> > ', '- ', '-\t', '* ', '+ ', '1. ', '1) ', '2. ', '10. ', '-', '-     ', '  - ', '    - ', '> - ', '- > ', '[^a]: '];
const bodies = ['', '', '', '正文', '**粗', 'a|b', '| a | b |', '| 甲 \\| 乙 | `c|d` |', '|-|-|', '| :-: | --- |', '|---|', '-|-', '# 题', '## 题 ##', '#', '#无', '####### 七', '===', '---', '--', '- - -', '***', '___',
  '```', '```js', '``` a`b', '````', '~~~', '~~~~ x', '$$', '$$ x $$', '$$a$$ 后', '\\[', '\\]', '\\[ x \\]', '\\begin{align}', '\\end{align}', '\\begin{foo}', '<!--', '-->', '<!-- x -->', '# 注释里', '<div>', '</div>', '<div', '<b>', '<a href="x">', '<a b=c/>', '<b> 后',
  '<script>', '</script>', '<pre>x</pre>', '<?x', '?>', '<!DOCTYPE a>', '<![CDATA[', ']]>', '[a]: b', '[a]:', 'b "t"', '[a]: <b c> "t', '"t"', '[a]: b "t" x', '[a]: javascript:1', '[a\\]]: (x)', '[^b]: 注', '[^b]:', '[x] 办', '...', '1.', '甲  ', '\u3000字', '\\'];
const ends = ['\n', '\n', '\n', '\n', '\n\n', '\r\n', '\r', ' \n', '\t\n', ''];
const texts = [];
for (const file of ['samples', 'docs', 'docs/decisions', 'docs/decisions/007-workspace', 'docs/pitfalls', 'docs/research', '.']) {
  for (const f of fs.readdirSync(path.join(root, file))) if (f.endsWith('.md')) texts.push(fs.readFileSync(path.join(root, file, f), 'utf8'));
}
const real = texts.length;
for (let i = 0; i < count; i++) {
  let text = '';
  const palette = Array.from({ length: 5 }, () => pick(bodies));
  for (let n = 1 + random(12); n > 0; n--) text += pick(starts) + (random(4) ? '' : pick(starts)) + pick(random(3) ? palette : bodies) + pick(ends);
  texts.push(text);
}
const got = actual(texts);
let wrong = 0, wrongReal = 0;
const examples = [];
texts.forEach((text, i) => {
  const want = expected(text);
  if (JSON.stringify(want) === JSON.stringify(got[i])) return;
  wrong++;
  if (i < real) wrongReal++;
  examples.push([text, want, got[i]]);
});
examples.sort((a, b) => a[0].length - b[0].length);
for (const [text, want, have] of examples.slice(0, 6)) {
  const at = want.findIndex((w, i) => w !== have[i]);
  console.log(JSON.stringify(text.slice(0, 300)), '\n  应为', JSON.stringify(want.slice(Math.max(0, at), at + 3)), '\n  现在', JSON.stringify(have.slice(Math.max(0, at), at + 3)));
}
console.log(`真实文稿 ${real} 篇，不一致 ${wrongReal}；随机 ${count} 篇，不一致 ${wrong - wrongReal}`);
process.exitCode = wrong ? 1 : 0;
