// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 哪些字算公式，照预览的来（公式认得比GitHub宽是有意的，见 ADR-003）。这里跑预览自己的解析器，把答案存成编辑区的对照用例：
// Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/math-cases.json，每条是 [源码, 独占几行的 [起始行, 结束行后一行]…, 夹在字里的内容…]。
// 编辑区的测试是 MathParityTests；Web/Preview/test/math.test.mjs 核对这份答案和现在的预览一致，改了 mathPlugin 要重新生成。
//
// 用法：node scripts/gen-math-fixtures.mjs（先在 Web/Preview 里 npm ci）
// 只收没有引用、列表、表格、HTML 的样例：那几种里面的多行公式，编辑区本来就不认（docs/known-issues.md）。
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { BARE_MATH_ENVS, createMarkdown } from '../Web/Preview/src/markdown.mjs';

export const FIXTURE = new URL('../Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/math-cases.json', import.meta.url);

const HAND_PICKED = [
  // 每一种写法
  '中文\\(a_1 * b_2 * c\\)中文', '段内 \\[x * y * z\\] 也算', '\\[\nx_1 * y * z\n\\]', '\\[ x \\]', '甲\n\\[\nx\n\\]\n乙',
  '# 标题 \\(x*y*z\\)', '**粗 \\(a*b\\) 体**', '[链接 \\(x\\)](a.md)', '\\(a\nb\\)', '中文$x$中文', '$$x$$', '甲 $$x$$ 乙',
  '正文 \\begin{align}x\\end{align} 乙', '\\begin{foo}\nx\n\\end{foo}', '\\begin{align}\nx * y * z', '\\begin{align} x \\end{align} 后文',
  // 转义，和不带反斜杠的括号
  '\\\\(x\\\\)', '`\\(`a\\)', '\\(`a\\)`', '\\( \\)', '\\(\u3000\\)', '$$ $$', '$$$$', '\\[\\]', '\\[不是链接\\](a.md)', '\\[a \\\\[2pt] b\\]', '\\(a\\\\\\)',
  '\\(没有收尾', '没有开头\\)', '\\(a\n\nb\\)', '\\[a\\)', '价格 $5 和 $10', '$ x$', '$x $', '\\$x$', '$x\\$y$', '$$x$ 后', '$$x\\$$', '$$x\\\\$$',
  // 收尾后面还有字的，不能往下吞
  '$$E=mc^2$$ 是质能方程。\n\n正文\n\n$$F=ma$$\n\n后文', '$$a$$ 和 $$b$$', '\\[1\\] 张三\n\n正文\n\n见 \\[2\\]\n\n后文',
  '$$\na\n$$ 其中\n\n正文\n\n$$\nb\n$$\n\n后文', '\\[\na\n\\] 其中\n\n\\[\nb\n\\]\n', '$$\na\n\nb\n$$ 后文\n\n$$c$$',
  // 没有收尾的不算，后面的照常
  '$$100一张\n\n# 地址\n某处', '\\[\n没写完\n\n# 标题', '$$\nx\n', '$$', '\\[',
  // 空的、缩进、行尾空白、换行符
  '$$\n$$', '$$$$\nx\n$$', '   \\[\n   x\n   \\]', '$$x$$ \t', '$$x$$\u3000', '$$x$$\u00a0', '$$x$$\u200b', '$$\r\nx\r\n$$\r\n后文', '\\[\rx\r\\]\r后文',
  '$$ a\nb $$$ ', '$$x$$$', '$$\nx \\$$\ny\n$$',
  // 围栏里面的不算，公式里面的围栏不是围栏
  '```\n\\[\nx\n\\]\n```\n\\(y\\)', '\\[\n```\n\\]\n\\(y\\)', '```\n$$', '\\[\n# 不是标题\n\\]\n# 是标题',
];

const PIECES = [
  '$$', '$$', '\\[', '\\]', '$$x$$', '\\[x\\]', '$$x$$ 后', '\\[x\\] 后', '甲 $$', '甲 \\]', '$$ 甲', '\\[ 甲', '\\] 甲', '\\$$', 'x\\\\$$', '\\\\]', 'a\\\\\\]',
  '\\begin{align}', '\\end{align}', '\\begin{cases} x \\end{cases}', '\\end{align} 后', '\\begin{foo}', '\\end{foo}',
  '\\(a\\)', '\\(', '\\)', '甲\\(b_1*c\\)乙', '$a$', '$', '$5 和 $10', '$$$', '$$$$', '`\\(`', '`$$`', '**粗', '体**', '*斜*', '```', '# 标题 \\(x\\)', '正文', '\u3000', '', '', '',
];

/** 线性同余，只为每次跑出来一样。 */
function randomTexts(count) {
  let seed = 20261225;
  const next = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff; return (seed >>> 8) % n; };
  return Array.from({ length: count }, () => {
    // 一篇只用几种，开头和收尾才碰得上
    const palette = Array.from({ length: 5 }, () => PIECES[next(PIECES.length)]);
    const pick = () => palette[next(palette.length)];
    return Array.from({ length: 1 + next(9) }, () => {
      const line = Array.from({ length: [1, 1, 1, 2, 3][next(5)] }, pick).join(['', ' '][next(2)]);
      return ' '.repeat([0, 0, 0, 2, 3][next(5)]) + line + ['', '', '', ' ', '\t'][next(5)];
    }).join('\n');
  });
}

export const texts = () => [...HAND_PICKED, ...[...BARE_MATH_ENVS].map((name) => `甲\n\\begin{${name}}\nx * y * z\n\\end{${name}}\n乙`), ...randomTexts(900)];

/** 预览把哪些字当公式：独占的是行号，夹在字里的是去掉首尾空白的内容。 */
export function mathIn(md, text) {
  const blocks = [], inline = [];
  const visit = (tokens) => {
    for (const token of tokens) {
      if (token.type === 'math_block') blocks.push(token.map);
      if (token.type.startsWith('math_inline')) inline.push(token.content.trim());
      if (token.children) visit(token.children);
    }
  };
  visit(md.parse(text, {}));
  return [blocks, inline];
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const md = createMarkdown();
  const cases = texts().map((text) => [text, ...mathIn(md, text)]);
  fs.writeFileSync(FIXTURE, `[\n${cases.map((item) => JSON.stringify(item)).join(',\n')}\n]\n`);
  console.log(`${cases.length}条，有公式的${cases.filter(([, blocks, inline]) => blocks.length + inline.length).length}条`);
}
