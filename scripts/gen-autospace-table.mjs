// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 预览的中西文间距照编辑区来，编辑区的是系统加的，规则没有文档。这里到模拟器里去量（measure-autospace.swift），写两个文件：
//   Web/Preview/src/autospace-table.mjs  哪些字算中文、哪些算西文，逐个字符量的，预览照它判断
//   Web/Preview/test/autospace.json      一批句子的答案，每条是 [句子, [[后面那个字的位置, 千分之几的字号]…]]，预览的测试和它比
// 系统改了排法，App 的 AutospaceTests 会失败，重跑这个，再照新的结果改 autospace.mjs 里的规则。
//
// 用法：node scripts/gen-autospace-table.mjs <开着的模拟器的UDID>（约一分钟）
import { execFile, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

// 不写全角标点和弯引号：标成中文和标成英文，它们自己的宽度就不同，量不准
const SENTENCES = [
  // 常见的写法
  '参见GitHub的写作指南', '用Swift写的App都在这里', '第1章', '共3个', 'iOS 27的新接口', '看 Swift 的文档', 'Привет的', 'αβ的', '价格¥100元', '￥100元', '价格€5的',
  '中文', 'English words', '12345', '汉字和假名あいう', '',
  // 括号只在外侧加
  '中(A)中', '函数f(x)的值', '(甲)和(乙)', '见图(一)A', '甲((乙))丙', 'A(甲)B',
  // 日、月挨着数字只加一点，挨着别的不加；了、弓、卜这些都不加
  '2026年12月27日发布Swift', '3月5日', '1日游', '日本A队', '每月A次', '12日(周日)', '用了Swift', '写了3天', 'A弓1卜B丨2丫C卩3彡D彳E', '了(A)了', '目A白1自B',
  // 加的标点和符号
  '100%的', '涨5%以上', '约%s个', 'C++的', '用A+B的办法', '中/英', '和/或', '给@张三', 'a@b.com的', '甲~5天', '甲|乙', '{甲}', '甲<<A>>乙', '§3的', '5×5的', '甲→乙', '甲≥5',
  '①号', '½杯', 'Ⅷ章', 'm²的', '‰的', '«甲»', '甲·A', '™甲℃',
  // 不加的
  '#标签', 'C#的', '甲&A&乙', '甲-A-乙', '甲_A_乙', '甲.A.乙', '甲:A:乙', '甲,A,乙', '甲;A;乙', '甲!A!乙', '甲?A?乙', '甲=A=乙', '甲<A>乙', '甲"A"乙', "甲'A'乙", '甲[A]乙',
  '甲\\A\\乙', '甲*A*乙', '甲^A^乙', '甲`A`乙', '甲$5', '甲$A$乙', '甲…A', '甲—A', '甲•A', '№5的', '30℃以上',
  // 全角的字母、数字算中文；假名、注音也是，谚文不是
  'ＡＢ甲A', '１号A１', 'あAい', 'カABCー', '々A', 'ゝA', '〇A', 'ㄅA', '한글A中', 'ﾊﾝA甲',
  // 组合起来的、看不见的、占两个编码单元的
  'é的', 'e\u0301的', 'が1', 'か\u30991', '甲\u200bA', 'A\u2060甲', '甲\u00adA', '甲\u061cA', '电话\u202d138\u202c找我', '甲\u2068A\u2069乙', '甲\u200dA', '甲\u00a0A', '甲\u3000A', '😀A甲', '甲😀A', '甲👨‍👩‍👧A', 'A☀️甲', 'A𠀀B', '𝐀甲𝐁', '日𝐀了',
];

const [device] = process.argv.slice(2);
if (!device) throw new Error('要给模拟器的UDID');

const folder = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'autospace-'));
const tool = path.join(folder, 'measure-autospace');
const xcrun = (...args) => execFileSync('xcrun', args, { encoding: 'utf8' }).trim();
xcrun('--sdk', 'iphonesimulator', 'swiftc', '-O', '-target', 'arm64-apple-ios27.2-simulator',
  '-sdk', xcrun('--sdk', 'iphonesimulator', '--show-sdk-path'), '-o', tool, fileURLToPath(new URL('measure-autospace.swift', import.meta.url)));

// 分几截同时量。0x33480 往后没有字了
const starts = [0x20, 0x3000, 0x6800, 0xa000, 0xc800, 0x10000, 0x17000, 0x20000, 0x27000, 0x2e000, 0x33480];
const measured = JSON.parse(`[${xcrun('simctl', 'spawn', device, tool, JSON.stringify(SENTENCES)).split('\n')}]`);
const parts = await Promise.all(starts.slice(1).map((end, i) => promisify(execFile)(
  'xcrun', ['simctl', 'spawn', device, tool, starts[i].toString(16), (end - 1).toString(16)], { maxBuffer: 1 << 26 })));
fs.rmSync(folder, { recursive: true });
// 弯引号不归这条规则：它自己带着留白，标成中文和标成英文宽度不同，量出来的差不是间距
const quotes = new Set([...'‘’“”'].map((quote) => quote.codePointAt(0).toString(16)));
const rows = parts.flatMap(({ stdout }) => stdout.trim().split('\n')).map((line) => line.split(' ')).filter(([hex]) => !quotes.has(hex));

// 「中X」「X中」「AX」「XA」：挨着西文才加的是中文，挨着汉字才加的是西文，左右括号各加一边。再冒出别的，autospace.mjs 的规则也要跟着改
const kinds = Map.groupBy(rows, ([, pairs]) => pairs);
const lone = (pairs) => (kinds.get(pairs) ?? []).map(([hex]) => String.fromCodePoint(parseInt(hex, 16))).join('');
if (lone('1000') !== '(' || lone('0100') !== ')') throw new Error(`只在一边加的不是一对括号了：${lone('1000')} ${lone('0100')}`);
const unknown = [...kinds.keys()].filter((pairs) => !['0000', '0011', '1100', '1000', '0100'].includes(pairs));
if (unknown.length) throw new Error(`有新的类别：${unknown.map((pairs) => `${pairs} ${lone(pairs)}`)}`);

// 连着的合成一段。没有分配的码位量不了，不隔断
function table(name, wanted) {
  const ranges = [];
  let isOpen = false;
  for (const [hex, pairs] of rows) {
    if (pairs !== wanted) isOpen = false;
    else if (isOpen) ranges.at(-1)[1] = hex.toUpperCase();
    else isOpen = ranges.push([hex.toUpperCase()]) > 0;
  }
  const lines = [''];
  for (const range of ranges.map((ends) => ends.join('-'))) {
    if (lines.at(-1).length + range.length > 130) lines.push('');
    lines[lines.length - 1] += `${lines.at(-1) && ' '}${range}`;
  }
  return `export const ${name} = \`\n${lines.join('\n')}\n\`;\n`;
}

const preview = new URL('../Web/Preview/', import.meta.url);
fs.writeFileSync(new URL('test/autospace.json', preview), `[\n${SENTENCES.map((text, i) => JSON.stringify([text, measured[i]])).join(',\n')}\n]\n`);
fs.writeFileSync(new URL('src/autospace-table.mjs', preview), `// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 由 scripts/gen-autospace-table.mjs 在 iOS ${xcrun('simctl', 'getenv', device, 'SIMULATOR_RUNTIME_VERSION')} 上量出来的，不要手改。写成十六进制区间。

// 中文这边：挨着西文时系统会加间距的字。汉字、假名、注音、彝文，全角的字母、数字和一部分符号
${table('HAN', '0011')}
// 西文这边：挨着汉字时会加的。字母、数字，¥、€、×、→这类符号，标点只有一部分；$、=、<、>不在里面
${table('WESTERN', '1100')}`);
console.log(`量了 ${rows.length} 个字符：中文 ${kinds.get('0011').length}，西文 ${kinds.get('1100').length}`);
