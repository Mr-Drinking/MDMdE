// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 问 GitHub 的 Markdown 接口：`*`、`_`、`~` 在哪些地方能变成粗体、斜体、删除线，`www.` 在哪些地方是网址。答案存成编辑区（swift test）和预览
// （Web/Preview/test/emphasis.test.mjs）共用的对照用例，放在 Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/：
//   emphasis-cases.json  格式栏的「定界符+选区+定界符」：github 是在 GitHub 上生不生效，commonMark 是在 markdown-it（CommonMark 0.31）里
//   inline-cases.json    行内样例里各有没有粗体、链接这些
//   styled-cases.json    符号、`~` 和 `~~`、换行、网址两头的标记、随机串，每条是 [源码, GitHub 渲染的样子]，样子的写法见 styled()
//   www-cases.json       `www.` 开头的网址到哪儿为止，每条是 [源码, GitHub 认出来的网址]
//   punctuation.json     逐个码位问出来的标点和空白，写法和 EmphasisRules.swift、emphasis.mjs 里的表一样
// 和 GitHub 不一样的样例，现在怎么显示就怎么记在第三项，原因写在 DIFFERENT 里。
//
// 用法：node scripts/gen-github-fixtures.mjs [存回应的目录]
// 不登录，每个 IP 一小时只能调 60 次，跑一趟用 3 次。给了目录就把问的和答的存在那里，再跑时内容没变的不重发。
// 请求里只有下面这些样例。依赖 Web/Preview 里装好的 markdown-it（先在那里 npm ci）。
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// ---- 样例 ----

const EMPHASIS = {
  markers: ['**', '*', '~~'],
  befores: ['', '这是', 'This is ', '他说：', '（', 'a', '价格', '第 1 条 '],
  inners: ['重点', '“重点”', '重点。', '（重点）', 'bold', '"bold"', 'bold.', '重 点', '！', '￥100', 'A→B'],
  afters: ['', '后文', ' after', '。', '，后文', 'b', '）', '\n下一行'],
};

const INLINE = [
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
  // samples/cjk-emphasis-cases.md 里的，别处没有的几条
  '中文**加粗**中文',
  '他说*“好的”*然后离开',
  '价格~~（原价）~~已调整',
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
  '没有协议的 //a.com/b 和 //www.a.com',
  // 尖括号里没加反引号的代码不是链接，里面的标记也不算
  '控件 <local:MyControl/> 和 Vec<settings::Config>',
  '**<xsl:*a*b>** 和 `<Settings:Key>`',
  '<vm:Main.me/> www.a.com',
  '<https:a.com> 与 <mailto:a@b.com>',
  // 删除线边界
  '~~有效删除~~',
  '~单波浪也是删除~',
  '~~~三波浪不是删除~~~',
  // 代码里的、链接文字里的不和外面的配对
  '`a~b`~中~',
  '[甲~乙](b.md)~丙',
  '中~[甲~乙](b.md)',
  '[中~中](b.md)和[中~中](b.md)',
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
  '# ¥_甲_ 乙',
  // 块前缀后面算行首，不看前面的 >
  '>*“甲**',
];

// 编辑区和预览跟 GitHub 不一样的。GitHub 改了、或者两边改成一致了，生成时就会报错，提醒把这里删掉
const DIFFERENT = {
  www: {
    // GitHub 把网址后面的中文标点、连着的正文都算进地址，点开是错的。这里到标点为止，和 `https://` 开头的一样
    'www.a.com，谢谢': ['www.a.com'],
    'www.a.com。': ['www.a.com'],
    'www.a.com/a、www.b.com': ['www.a.com/a'],
    'www.a.com/a…': ['www.a.com/a'],
    'www.a.com”': ['www.a.com'],
    'www.a.com/甲）乙': ['www.a.com/甲'],
    '(www.a.com）': ['www.a.com'],
    'www.a.com＋': ['www.a.com'],
    'www.a.com\u00a0甲': ['www.a.com'],
    'www.，甲': ['www'],
  },
};

function symbolCases() {
  const all = [
    '价格**¥100**元', '共**100€**左右', '面积**20㎡**左右', '温度**30℃**以上', '**重点→**后文', '涨幅**+5%**左右',
    '价格**¥100**元，折后**“八折”**起。',
  ];
  for (const m of ['*', '_', '__', '~~', '***']) {
    all.push(`价格${m}¥100${m}元`, `共${m}100€${m}左右`, `面积${m}20㎡${m}左右`, `温度${m}30℃${m}以上`, `${m}重点→${m}后文`,
      `价格${m}¥100${m}元，折后${m}“八折”${m}起。`, `涨幅${m}+5%${m}左右`, `涨幅${m}5%+${m}左右`);
  }
  // 符号在标记外面
  for (const m of ['**', '*', '_', '__', '~~']) {
    all.push(`¥${m}100${m}元`, `100€${m}左右${m}`, `¥${m}“100”${m}元`, `100€${m}“左右”${m}`, `中${m}“左右”${m}€`, `→${m}重点${m}←`,
      `→${m}“重点”${m}←`, `→${m}重点。${m}←`, `+${m}“重点”${m}+`, `“${m}¥100${m}”`, `（${m}30℃${m}）`);
  }
  // 各种符号，挨着标记的里外两侧
  const around = (m, s) => all.push(`中${m}${s}1${m}中`, `中${m}1${s}${m}中`, `中${m}${s}${m}中`, `a${m}${s}b${m}c`, `a${m}b${s}${m}c`,
    `中${s}${m}中${m}${s}中`, `中${s}${m}“中”${m}${s}中`, `中 ${m}${s}1${s}${m} 中`);
  for (const s of [...'¥€£¢₩₿℃℉㎡㎏℡№→←↑⇒↔+=<>^|×÷±≈≠≤∞√°©®™§¶㊗㈱■●★☆✓✔♪＋＝￥～＜＞｜＾｀￠￡￢´¨¯゛〒〓〜〇①½²㍿😀☀💯⚠',
    '❤️', '👍🏽', '👨‍👩‍👧', '🇨🇳', '1️⃣', '⚠️', ...'“。、%-#中']) around('**', s);
  for (const m of ['*', '_', '__', '~~', '***']) for (const s of '¥℃→+＋￥～°©😀“') around(m, s);
  // 夹在西文里的，和套在一起的
  all.push('Acme**©**2026', 'Acme**® Pro**max', 'the**Acme®**brand', 'the**Acme™**brand', 'at**30°**angle', 'at**30°C**now', '**Acme™**brand',
    'price**$5**each', 'x**=1**y', 'x*±1*y', 'snake_©_case', 'snake_a©_case', '©_name_', 'a__™__b', '™__name__®', 'the~~Acme®~~brand',
    'at~~30°~~angle', 'é**è**é', 'a**«b»**c', 'a**‘b’**c', 'a**½**b');
  all.push('***中***', '中***中***中', '中***¥1***中', '中***1¥***中', '中***“中”***中', '**a*b*c**', '*a**b**c*', '***a** b*', '***a* b**',
    '**a *b***', '*a **b***', '中**¥*1*元**中', '中**a*¥*c**中', '中**a*¥b*c**中', '中*¥**1**元*中', '中*a**¥b**c*中', '中**“a*b*c”**中',
    '中**a*“b”*c**中', '中**a *“b”* c**中', '中**a_¥b_c**中', '中**a _¥b_ c**中', '中_a**¥b**c_中', '（_a**¥b**c_）', '__a_b_c__', '__a _¥_ c__',
    '*__¥1__*', '__*¥1*__', '中*__¥1__*中', '中__*¥1*__中', '中**¥1**2**¥3**中', '中**1¥**2**3¥**中', '中**中**中**中**中', '中*中**中*中**中',
    '中**中*中**中*中', 'a***b***c', 'a****b****c', 'a***b*c**d', 'a***b**c*d', 'a**b***c***d**e', '中**→*→*→**中', '😀***😀***😀', '😀_😀_😀',
    '（_¥_）', '（__→__）');
  return all;
}

function tildeCases() {
  const all = [];
  for (const m of ['**', '*', '***', '_', '__']) {
    for (const before of ['', '中', '“', '中 ']) for (const after of ['', '中', '”', ' 中']) for (const s of ['中', '“中”', '¥1', '1。']) {
      all.push(`${before}${m}~~${s}~~${m}${after}`, `${before}~~${m}${s}${m}~~${after}`);
    }
  }
  for (const m of ['**', '*', '_']) {
    all.push(`中${m}~~中${m}~~中`, `中${m}中~~${m}中~~`, `中~~中~~${m}中${m}中`, `中${m}中${m}~~中~~中`, `中~~中${m}中~~中${m}中`,
      `中${m}中~~中${m}中~~中`, `中${m}~~中~~中${m}中`, `中${m}中~~中~~${m}中`, `中~~${m}中${m}中~~中`, `中~~中${m}中${m}~~中`, `“~~${m}中${m}`,
      `中~~${m}中${m}`, `中~~${m}“中”${m}`, `“~~${m}“中”${m}`, `${m}中${m}~~中`, `${m}“中”${m}~~中`, `${m}“中”${m}~~”`, `~~${m}“中”${m}`,
      `中~~~~${m}“中”${m}~~~~中`, `“~~~~${m}“中”${m}~~~~”`, `中~~ ${m}“中”${m} ~~中`, `中\\~\\~${m}“中”${m}`, `中${m}\\~中${m}中`);
  }
  all.push('中~~~~中~~~~中', '中~~~~~中~~~~~中', '中~~中~~~~中~~中');
  // 单个的
  for (const m of ['**', '*', '***', '_', '__', '~~']) {
    all.push(`中~${m}中${m}~中`, `中${m}~中~${m}中`, `~${m}中${m}~`, `${m}~中~${m}`, `~${m}中~${m}`, `${m}~中${m}~`, `~中${m}中~中${m}`, `${m}中~中${m}中~中`,
      `中${m}中~中${m}`, `中~中${m}中${m}中~中`, `“~${m}“中”${m}~”`, `~${m}“中”${m}`, `中~${m}“中”${m}`);
  }
  all.push('工期3~5天，返工6~10天', '3~5天', '2020~2026，1~9', '¥1~2¥，3~4℃', '~中~', '中~中~中', '中~“中”~中', '中~“中”~”', '中 ~中~ 中', '中 ~ 中 ~ 中',
    '~ 中~', '~中 ~', '用 ~/Library 和 ~/Downloads 两处', '~/a/b~', 'H~2~O', '~中~中~中~', '~中\n中~', '中\\~中~中~', '中~中\\~中~',
    // 一个和两个配不上，还会把中间的一起作废
    '~中~~', '~~中~', '~~中~~中~', '~中~~中~~', '~中~中~~', '~~中~中~~', '~~3~5天，6~7天~~', 'a~b~~c~d~~e', 'a~~b~c~~d~e', '1~2~~3~~4~5', '“~中~~”中~~',
    '“~中~~”~中~', '~a~~b~~c~', '~~a~b~c~~', '~a ~b~ c~', '中~中~~中~~中~中', '中~~~中~中', '中~中~~~中');
  // 三个开头的是代码围栏，不在这里问
  return all.filter((text) => !text.startsWith('~~~'));
}

// `*` 和 `**` 紧挨着混写，开头要跳过配不上的往前找
const NESTED = ['文（~~*a**a**。+→**', '（*a**a**）**', '（*a**a**。a**', '*a**a**a**', '**a*a**a*', '（**a*a*）*', '（*a*a**）**a**', '“*a**a**”**a*', '***a**a*a**',
  '（_a__a__）__', '（*a**a**）**a**', '（**a**a*）**a***', '*（**a*a**）a**', '（*中**中**。→**中', '（*a***a***）***', '（***a*a**）***a*', '*a**a***a**a*'];

// 网址两头的标记是正文的，不算进网址
const ADDRESS_EDGES = ['**', '*', '***', '_', '__', '~', '~~'].flatMap((m) => ['https://a.com', 'https://a.com/b', 'www.a.com', 'www.a.com/b'].flatMap((address) => [
  `${m}${address}${m}`, `甲 ${m}${address}${m} 乙`, `${m}${address} 甲${m}`, `${m}甲 ${address}${m}`, `甲 ${address}${m} 乙`,
]));

const WWW = ['www.a.com', '甲 www.a.com 乙', '甲www.a.com', '甲，www.a.com', '（www.a.com）', '(www.a.com)', '"www.a.com"', "'www.a.com'", '“www.a.com”', 'awww.a.com', '-www.a.com',
  '/www.a.com', ':www.a.com', '甲\nwww.a.com\n乙', '　www.a.com', '甲\u00a0www.a.com', '&nbsp;www.a.com', '\\www.a.com', '\\*www.a.com', '甲\\ www.a.com', 'www\\.a.com',
  '*www.a.com*', '**www.a.com**', '_www.a.com_', '_www.a.com_ 甲', '__www.a.com__', '~www.a.com~', '~~www.a.com~~', '甲**www.a.com**', '**甲www.a.com**',
  // 到哪儿为止
  'www.a.com.', 'www.a.com!!)', 'www.a.com?', 'www.a.com:', 'www.a.com;', 'www.a.com,b', "www.a.com'", 'www.a.com"', 'www.a.com/"a"', 'www.a.com/a*', 'www.a.com/a**b**', 'www.a.com/*a*b',
  'www.a.com/a_b_c', 'www.a.com/~a/~b', 'www.a.com/(a)', '(www.a.com/(a))', '(www.a.com/a))', 'www.a.com/(a', 'www.a.com/a)b', 'www.a.com/a?b=1&c=2', 'www.a.com/a?b=1&amp;',
  'www.a.com/a&copy;', 'www.a.com/a&1;', 'www.a.com/;;', 'www.a.com/a;b', 'www.a.com/a[b]c', 'www.a.com]', 'www.a.com/`a`', 'www.a.com/$a$', 'www.a.com/a\\_b', 'www.a.com\\*', 'www.a.com\\',
  'www.a.com<b>甲</b>', 'www.a.com/a<b', 'www.a.com甲', 'www.a.com/甲/乙 丙', 'www.a.com//', 'www.a.com/a--b', 'www.a.com:80/a', 'www.a.com/a:b', 'www.a.com/a|b', 'www.a.com🎉',
  // 域名
  'www.', 'www', 'www.a', 'www.a b', '甲 www. 乙', 'www.甲.com', 'www.a..b', 'www.-a.com', 'WWW.a.com', 'Www.a.com', 'www.a_b.com', 'www.a.b_c', 'www.a.com_b', 'www.a_b.c.d', 'www.a.com_', 'www.a.com_ 甲',
  'www.a_b.甲', 'www.甲_a.com', 'www._', 'www.a.b.c.d.e.f.g.h.i.j_k', 'www.a.b.c.d.e.f.g.h.i.j.k_l', 'www.www.a.com', 'www.a.com/www.b.com', 'www.a.com www.b.com',
  // 别的写法旁边、里面
  'https://www.a.com', 'https://a.com/www.b.com', 'https://a.com www.b.com', '`www.a.com`', '`a`www.a.com', '`a` www.a.com', '$www.a.com$', '<www.a.com>', '<b>www.a.com</b>', '<b> www.a.com</b>', '甲</a> www.a.com', '<a name="x"/> www.a.com', '<a name="x"> www.a.com', '<a name="x"></a> www.a.com',
  '[www.a.com', '[甲 www.a.com]', '[甲 [乙] www.a.com]', '[甲] www.a.com', '[甲]] www.a.com', '甲] [乙 www.a.com', '\\[甲 www.a.com', '![甲 www.a.com', '[甲](b.md)www.a.com', '[甲](b.md) www.a.com',
  '[甲 www.a.com](b.md)', '[甲 www.a.com](b.md) www.b.com', '[甲 [乙](b.md) www.a.com', '![甲 www.a.com](b.png)', '- [ ] www.a.com', '# www.a.com', '> www.a.com', '1. www.a.com',
  '| 甲 |\n| --- |\n| www.a.com |\n| 乙 www.a.com/a\\|b |', ...Object.keys(DIFFERENT.www)];


const LINE_BREAKS = ['中**\n中**中', '中**中**\n中', '中**“中”**\n中', '中\n**“中”**中', '中\n**“中”**\n中', '中~~“中”~~\n中', '中\n~~“中”~~\n中'];

// 固定种子，每次生成的都一样（mulberry32）
function randomCases(count, seed, pieces, isWanted) {
  let state = seed;
  const random = () => {
    state = (state + 0x6D2B79F5) >>> 0;
    let t = Math.imul(state ^ (state >>> 15), state | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 2 ** 32;
  };
  const total = pieces.reduce((sum, [, weight]) => sum + weight, 0);
  const pick = () => {
    let at = random() * total;
    return pieces.find(([, weight]) => (at -= weight) < 0)[0];
  };
  const all = new Set();
  while (all.size < count) {
    const length = 4 + Math.floor(random() * 12);
    const text = `文${Array.from({ length }, pick).join('')}`.trimEnd();
    if (isWanted(text)) all.add(text);
  }
  return [...all];
}

// 片段和权重
const MARKS = [['中', 5], ['a', 3], ['1', 2], [' ', 3], ['¥', 2], ['℃', 2], ['→', 2], ['“', 2], ['”', 2], ['。', 2], ['、', 1], ['（', 1.5],
  ['）', 1.5], ['+', 1.5], ['😀', 1.5], ['*', 4], ['**', 7], ['***', 2], ['_', 4], ['__', 3], ['~~', 5], ['~', 5]];
// 没有会断开网址的中文标点（见 DIFFERENT）。`https://` 开头的后面留空格：它到哪儿为止照 linkify-it，不照 GitHub
const ADDRESSES = [['www.', 6], [' www.a.com', 5], [' https://a.com/a ', 2], ['a', 3], ['中', 2], ['.', 2], ['/', 2], [' ', 4], ['*', 2], ['**', 3], ['_', 3], ['~', 2], ['~~', 2],
  ['(', 1.5], [')', 1.5], ['[', 1], [']', 1], ['?', 1], ['!', 1], [':', 0.5], ['-', 1], ["'", 0.5]];

// 要问的码位：标点、符号、空白、格式符各类的全部，控制符，再加几个字母、数字、附加符号作对照。
// 换行会断行，在 LINE_BREAKS 里问（回车读进来就换成换行了，不问）；`*`、`\`、`~` 挨着标记时有别的意思，问不出来
function codePointsToAsk() {
  const all = [...'中あ한éßжאعกⅧ〇ⁿªº\u0300\uFE0F\u20E3\uE000\uFFFD'].map((c) => c.codePointAt(0));
  for (let code = 1; code <= 0x10FFFF; code += 1) {
    if (code >= 0xD800 && code <= 0xDFFF) continue;
    if (code < 0xA0 || /[\p{P}\p{S}\p{Z}\p{Cf}]/u.test(String.fromCodePoint(code))) all.push(code);
  }
  return [...new Set(all)].filter((code) => !'\n\r*\\~'.includes(String.fromCodePoint(code))).sort((a, b) => a - b);
}

// ---- 问 ----

const store = process.argv[2];
async function render(name, text) {
  const saved = store && { asked: path.join(store, `${name}.md`), answered: path.join(store, `${name}.html`) };
  if (saved && fs.existsSync(saved.answered) && fs.readFileSync(saved.asked, 'utf8') === text) return fs.readFileSync(saved.answered, 'utf8');
  const response = await fetch('https://api.github.com/markdown', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'User-Agent': 'fixture-check' },
    body: JSON.stringify({ text, mode: 'gfm' }), // 别的模式不渲染删除线、任务列表
  });
  const html = await response.text();
  if (!response.ok) throw new Error(`GitHub 回了 ${response.status}：${html}`);
  if (saved) {
    fs.mkdirSync(store, { recursive: true });
    fs.writeFileSync(saved.asked, text);
    fs.writeFileSync(saved.answered, html);
  }
  return html;
}

// 一次问许多条：拼成一篇，每条前面放一个编号段落，回来按编号切开
async function renderEach(inputs) {
  const label = (index) => `K${String(index).padStart(5, '0')}K`;
  // 开头是 ~~~ 的会当成围栏，一直吞到文末，放在最后
  const unique = [...new Set(inputs)].sort((a, b) => a.startsWith('~~~') - b.startsWith('~~~'));
  const html = await render('cases', unique.map((input, index) => `${label(index)}\n\n${input}\n`).join('\n'));
  const parts = html.split(/<p(?: dir="auto")?>(K\d{5}K)<\/p>/).slice(1);
  assert.deepEqual(parts.filter((_, i) => i % 2 === 0), unique.map((_, index) => label(index)), '编号应齐全、按次序');
  return new Map(unique.map((input, index) => [input, parts[index * 2 + 1].trim()]));
}

// 逐个码位问：开头的 U<码位> 就是编号。返回其中没有变成粗体的
async function codePointsNotBold(name, codes, wrap) {
  const id = (code) => `U${code.toString(16).toUpperCase()}`;
  const html = await render(name, codes.map((code) => `${id(code)}${wrap(String.fromCodePoint(code))}\n`).join('\n'));
  const paragraphs = [...html.matchAll(/<p(?: dir="auto")?>(U[0-9A-F]+)([\s\S]*?)<\/p>/g)];
  assert.deepEqual(paragraphs.map((p) => p[1]), codes.map(id), '编号应齐全、按次序');
  return codes.filter((_, index) => !paragraphs[index][2].includes('<strong>'));
}

// ---- 整理 ----

const ENTITIES = { lt: '<', gt: '>', amp: '&', quot: '"', '#39': "'" };
const STYLES = { strong: 'strong', em: 'em', del: 'del', s: 'del' };

/** 一段 HTML 显示成什么样：有样式的字圈成 [样式:字]，样式按字母排、用 + 连，别的照写。没生效的标记留在字里。 */
export function styled(html) {
  const open = [];
  const runs = [];
  for (const [, slash, tag, , text] of html.replace(/<br ?\/?>\n?/g, '\n').matchAll(/<(\/?)(\w+)([^>]*)>|([^<]+)/g)) {
    if (slash) assert.equal(open.pop(), tag, html);
    else if (tag) open.push(tag);
    if (!text) continue;
    const styles = [...new Set(open.map((name) => STYLES[name]).filter(Boolean))].sort().join('+');
    const plain = text.replace(/&(#?\w+);/g, (_, name) => ENTITIES[name]);
    if (runs.at(-1)?.styles === styles) runs.at(-1).text += plain;
    else runs.push({ styles, text: plain });
  }
  return runs.map((run) => (run.styles ? `[${run.styles}:${run.text}]` : run.text)).join('');
}

/** 一段 HTML 里 `www.` 开头的网址，照显示的写 */
export function wwwLinks(html) {
  return [...html.matchAll(/<a [^>]*href="http:\/\/www[^>]*>([^<]*)<\/a>/g)].map(([, text]) => text.replace(/&(#?\w+);/g, (_, name) => ENTITIES[name]));
}

/** 一段 HTML 里各有没有粗体、链接这些 */
export function inlineFlags(html) {
  // GitHub 给标题加的锚点、给图片套的链接，不是文稿里写的
  const own = html.replace(/<a id="user-content[^>]*>[\s\S]*?<\/a>/g, '').replace(/<a [^>]*>(<img [^>]*>)<\/a>/g, '$1');
  return {
    hasStrong: /<(strong|b)[\s>]/.test(own),
    hasEmphasis: /<(em|i)[\s>]/.test(own),
    hasStrike: /<(s|del|strike)[\s>]/.test(own),
    // 代码块和预览的公式（<code class="math-tex">）不算
    hasCode: /<code( class="notranslate")?>/.test(own.replace(/<pre[\s\S]*?<\/pre>/g, '')),
    hasLink: /<a [^>]*href=/.test(own),
    hasImage: /<img [^>]*src=/.test(own),
  };
}

function ranges(codes) {
  const all = [];
  for (const code of codes) {
    if (all.at(-1)?.[1] === code - 1) all.at(-1)[1] = code;
    else all.push([code, code]);
  }
  const hex = (code) => code.toString(16).toUpperCase();
  return all.map(([first, last]) => (first === last ? hex(first) : `${hex(first)}-${hex(last)}`)).join(' ');
}

async function main() {
  const fixtures = new URL('../Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/', import.meta.url);
  const write = (name, text) => fs.writeFileSync(new URL(name, fixtures), text);
  const lines = (rows) => `[\n${rows.map((row) => JSON.stringify(row)).join(',\n')}\n]`;

  const emphasis = EMPHASIS.markers.flatMap((marker) => EMPHASIS.befores.flatMap((before) => EMPHASIS.inners.flatMap((inner) =>
    EMPHASIS.afters.map((after) => ({ marker, before, inner, after })))));
  const source = ({ marker, before, inner, after }) => before + marker + inner + marker + after;
  const groups = {
    symbols: symbolCases(), tildes: tildeCases(), nested: NESTED, lineBreaks: LINE_BREAKS, addressEdges: ADDRESS_EDGES,
    random: randomCases(2000, 20261225, MARKS, (text) => /[*_~]/.test(text)),
    // 碰巧拼成 [中](a) 的，两边对相对链接的写法不归这里管
    randomAddresses: randomCases(1000, 20261227, ADDRESSES, (text) => text.includes('www.') && !text.includes('](')),
  };
  const www = [...new Set([...WWW, ...groups.randomAddresses])];
  const github = await renderEach([...emphasis.map(source), ...INLINE, ...Object.values(groups).flat(), ...www]);

  const MarkdownIt = createRequire(new URL('../Web/Preview/package.json', import.meta.url))('markdown-it');
  const commonMark = new MarkdownIt('commonmark').enable('strikethrough');
  const isEmphasized = (html, { marker, before, inner, after }) => {
    const style = { '**': 'strong', '*': 'em', '~~': 'del' }[marker];
    const shown = styled(html).trimEnd();
    if (shown === `${before}[${style}:${inner}]${after}`) return true;
    assert.equal(shown, source({ marker, before, inner, after }), '要么整段生效，要么原样显示');
    return false;
  };
  write('emphasis-cases.json', `${lines(emphasis.map((c) => ({
    ...c, github: isEmphasized(github.get(source(c)), c), commonMark: isEmphasized(commonMark.render(source(c)), c),
  })))}\n`);

  write('inline-cases.json', `${lines(INLINE.map((input) => ({ input, ...inlineFlags(github.get(input)) })))}\n`);

  write('www-cases.json', `${lines(www.map((input) => {
    const [links, ours] = [wwwLinks(github.get(input)), DIFFERENT.www[input]];
    assert.notDeepEqual(ours, links, `${input}：和 GitHub 已经一致，从 DIFFERENT 里删掉`);
    return ours ? [input, links, ours] : [input, links];
  }))}\n`);

  const rows = (inputs) => [...new Set(inputs)].map((input) => {
    const shown = styled(github.get(input));
    // 标记以外的字一个不多、一个不少，免得切串了
    const bare = (text) => text.replace(/[*_~\\]/g, '');
    assert.equal(bare(styled(github.get(input).replace(/<\/?(strong|em|del|a)\b[^>]*>/g, ''))), bare(input));
    return [input, shown];
  });
  write('styled-cases.json', `{\n${Object.entries(groups).map(([name, inputs]) => `"${name}": ${lines(rows(inputs))}`).join(',\n')}\n}\n`);

  // 先把一个字夹在汉字和标记中间：变不成粗体的是标点或空白。再在标记前面留个空格，还变不成的是空白
  const asked = codePointsToAsk();
  const either = await codePointsNotBold('code-points', asked, (c) => `中**${c}中**中`);
  const whitespace = await codePointsNotBold('whitespace', either, (c) => ` **中${c}** 中`);
  write('punctuation.json', `${JSON.stringify({
    asked: ranges(asked), punctuation: ranges(either.filter((code) => !whitespace.includes(code))), whitespace: ranges(whitespace),
  }, null, 2)}\n`);

  const count = Object.values(groups).flat().length;
  console.log(`格式栏 ${emphasis.length} 条，行内 ${INLINE.length} 条，符号等 ${count} 条，网址 ${www.length} 条；问了 ${asked.length} 个码位`);
}

// 比真实路径，理由见 docs/pitfalls/preview-and-language-service.md
if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) await main();
