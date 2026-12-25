// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 用 VS Code 自己的源码跑出打分的对照数据，给 MarkdownCore.FuzzyMatch 的测试用（FuzzyMatchTests），写进
// Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/fuzzy-cases.json，每条是 [打的字, 名字, 分数, 对上的位置]，对不上的只有前两项：
//   strict  头一个字要落在词头，VS Code 筛补全列表时就这样
//   weak    头一个字落在哪儿都行，名字是中文时用
//
// 用法：node scripts/gen-fuzzy-fixtures.mjs <VS Code 1.151.1 的源码目录>
// 依赖 Web/Preview 里装好的 esbuild（先在那里 npm ci）。随机的那些种子固定，重跑结果一样。
import fs from 'node:fs';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const repository = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const require = createRequire(path.join(repository, 'Web/Preview/package.json'));
const [source] = process.argv.slice(2);
if (!source) throw new Error('要给 VS Code 的源码目录');

const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'fuzzy-'));
const bundle = path.join(folder, 'filters.mjs');
await require('esbuild').build({
  entryPoints: [path.join(source, 'src/vs/base/common/filters.ts')], bundle: true, format: 'esm', platform: 'node', outfile: bundle,
  tsconfigRaw: { compilerOptions: { experimentalDecorators: true, useDefineForClassFields: false } }, logLevel: 'error',
});
const { fuzzyScoreGracefulAggressive } = await import(pathToFileURL(bundle));
fs.rmSync(folder, { recursive: true });

const run = (firstMatchCanBeWeak) => ([typed, name]) => {
  const result = fuzzyScoreGracefulAggressive(
    typed, typed.toLowerCase(), 0, name, name.toLowerCase(), 0, { boostFullMatch: true, firstMatchCanBeWeak },
  );
  // 原来的写法是 [分数, 起点, 从后往前的各个位置]
  return result ? [typed, name, result[0], result.slice(2).reverse()] : [typed, name];
};

const TYPED = ['re', 'rm', 'road', 'raodmap', 'notes', 'rn', 'RN', '读', '笔记', '读记', '书笔', '2', '封面', 'png', '.md', 'img', 'tu', '第', '第一', '#第'];
const NAMES = [
  'README.md', 'roadmap.md', 'release-notes.md', '读书笔记.md', '读者来信与回复整理（第三稿，待校对）.md', '封面.png', 'dushu-cover.jpg', '图片/', 'img/',
  '2024 年总结.md', 'meetingNotes.md', 'IMG_0231.HEIC', '#第一章', '第一章：开始（上）',
];
const long = 'x'.repeat(126);
const PAIRS = [
  // 大小写、驼峰、一字不差
  ['README', 'README.md'], ['readme', 'README.md'], ['readme.md', 'README.md'], ['README.md', 'README.md'], ['Readme', 'README.md'],
  ['mn', 'meetingNotes.md'], ['mN', 'meetingNotes.md'], ['MN', 'meetingNotes.md'], ['eet', 'meetingNotes.md'], ['0231', 'IMG_0231.HEIC'], ['a', 'A'], ['ba', 'ab'],
  // 只认相邻两个打反了的
  ['roadmap', 'roadmap.md'], ['rodamap', 'roadmap.md'], ['roadmpa', 'roadmap.md'], ['oradmap', 'roadmap.md'], ['rodmap', 'roadmap.md'], ['rooadmap', 'roadmap.md'],
  ['roadnap', 'roadmap.md'], ['raodmpa', 'roadmap.md'], ['roadmap.dm', 'roadmap.md'], ['roadmapm.d', 'roadmap.md'], ['ntoes', 'release-notes.md'], ['读笔书记', '读书笔记.md'],
  // 连着的和隔开的怎么取舍
  ['reno', 'release-notes.md'], ['r-n', 'release-notes.md'], ['releasenotes', 'release-notes.md'], ['sn', 'release-notes.md'], ['cno', 'console'], ['cno', 'co_new'],
  ['foobar', 'foobar'], ['ob', 'foobar'], ['gp', 'Git: Pull'], ['LLL', 'SVisualLoggerLogsList'], ['TEdit', 'TextEdit'], ['ccm', 'cacheControlMode'], ['abc', 'xabc-azbzc'],
  // 汉字：前面是半角的分隔符才算词头
  ['读书笔记', '读书笔记.md'], ['记', '读书笔记.md'], ['总结', '2024 年总结.md'], ['年总结', '2024 年总结.md'], ['2024 年', '2024 年总结.md'], ['第三稿', '读者来信与回复整理（第三稿，待校对）.md'],
  ['笔记', '读书-笔记.md'], ['笔记', '读书 笔记.md'], ['笔记', '读书(笔记).md'], ['笔记', '读书（笔记）.md'], ['笔记', '读书、笔记.md'], ['笔记', '📒笔记.md'], ['笔记', '笔记'],
  ['笔记', '读书笔记-笔的故事和记录.md'],
  // 不规格化；代理对占两个；太长的截断
  ['é', 'é.md'], ['é', 'É.md'], ['（', '（草稿）.md'], ['😀', '😀.md'], ['m', '😀.md'], ['README.mdx', 'README.md'],
  ['z', `${long}z`], ['z', `${long}  z`], [`${long}xxxx`, `${long}xxxxx`], ['.', 'README.md'], ['docs/', 'docs/'],
];
for (const typed of TYPED) for (const name of NAMES) PAIRS.push([typed, name]);

// 随机串：字母表小，各个分支都压得到。种子固定
let seed = 20261225;
const random = (count) => {
  seed = (Math.imul(seed, 1103515245) + 12345) >>> 0;
  return (seed >>> 8) % count;
};
const ALPHABET = ['a', 'b', 'c', 'A', 'B', 'C', '-', '.', ' ', '_', '读', '书', '1', '#'];
const randomText = (length) => Array.from({ length }, () => ALPHABET[random(ALPHABET.length)]).join('');
while (PAIRS.length < 1600) {
  const name = randomText(1 + random(14));
  let typed = [...name].filter(() => random(2)); // 从名字里抽几个字，再打反一处、改几个大小写
  if (random(4) === 0) typed = [...randomText(1 + random(5))];
  if (!typed.length) continue;
  if (typed.length > 2 && random(3) === 0) {
    const index = random(typed.length - 1);
    [typed[index], typed[index + 1]] = [typed[index + 1], typed[index]];
  }
  const swapsCase = (letter) => (letter === letter.toLowerCase() ? letter.toUpperCase() : letter.toLowerCase());
  PAIRS.push([typed.map((letter) => (random(4) === 0 ? swapsCase(letter) : letter)).join(''), name]);
}

const lines = (cases) => `[\n${cases.map((one) => `    ${JSON.stringify(one)}`).join(',\n')}\n  ]`;
fs.writeFileSync(
  path.join(repository, 'Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/fuzzy-cases.json'),
  `{\n  "strict": ${lines(PAIRS.map(run(false)))},\n  "weak": ${lines(PAIRS.slice(0, 700).map(run(true)))}\n}\n`,
);
