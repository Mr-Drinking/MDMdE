// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 用无头 WebKit 实测预览页：功能覆盖、HTML/MathJax 安全过滤、内容安全策略、滚动同步精度、长文耗时，中西文间距和编辑区一致，链接分析和渲染结果一致，强调和 GitHub 一致。
// 用法：node test/verify.mjs（先执行node build.mjs），加--serve只启动本地演示。
// 需要 Playwright WebKit。结果打印到终端，截图存到系统临时目录（不写入仓库）。
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';

const root = fs.realpathSync(fileURLToPath(new URL('..', import.meta.url)));
const dist = fs.realpathSync(path.join(root, 'dist'));
const samples = fs.realpathSync(path.resolve(root, '../../samples'));
const demo = path.join(root, 'public/demo.html');
assert.deepEqual(fs.readdirSync(dist).sort(),
  ['index.html', 'links.js', 'preview.css', 'preview.js', 'third-party-notices.json', 'vendor'],
  'dist/只放App运行时需要的文件');

const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.md': 'text/markdown; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.woff2': 'font/woff2',
  '.png': 'image/png',
};
// 演示页与样例只在测试服务器上可用。解码并解析符号链接后再核对目录边界。
function resolveFile(url) {
  const pathname = decodeURIComponent(new URL(url, 'http://127.0.0.1').pathname);
  if (pathname === '/demo.html') return fs.realpathSync(demo) === demo ? demo : null;
  const sample = pathname.startsWith('/samples/');
  const base = sample ? samples : dist;
  const name = sample ? pathname.slice('/samples/'.length) : pathname.slice(1);
  const file = fs.realpathSync(path.join(base, name));
  return file.startsWith(base + path.sep) && fs.statSync(file).isFile() ? file : null;
}

const server = http.createServer((req, res) => {
  let file;
  try { file = resolveFile(req.url); } catch { res.writeHead(404).end(); return; }
  if (!file) { res.writeHead(404).end(); return; }
  res.writeHead(200, { 'content-type': TYPES[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).on('error', () => res.destroy()).pipe(res);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const origin = `http://127.0.0.1:${server.address().port}`;

if (process.argv.includes('--serve')) {
  console.log(`演示页：${origin}/demo.html（按Ctrl+C结束）`);
  await once(server, 'close');
  process.exit(0);
}

const shots = fs.mkdtempSync(path.join(os.tmpdir(), 'mdmde-preview-shots-'));
const { webkit } = await import('playwright');
const browser = await webkit.launch();
const page = await browser.newPage({ viewport: { width: 900, height: 1100 } });
const problems = [];
let phase = '常规';
page.on('console', (m) => { if (m.type() === 'error') problems.push({ phase, text: m.text() }); });
page.on('pageerror', (e) => problems.push({ phase, text: String(e) }));

const sample = fs.readFileSync(path.join(samples, 'gfm-kitchen-sink.md'), 'utf8');
await page.goto(`${origin}/demo.html`);
await page.waitForFunction(() => document.querySelector('#stats').textContent.length > 0);
assert.equal(await page.inputValue('#source'), sample, '演示页应载入仓库里的样例并完成预览');
await page.goto(`${origin}/index.html`);
await page.waitForFunction(() => !!window.MDPreview);
await page.evaluate((base) => window.MDPreview.setBase(base), `${origin}/samples/`);
const lines = sample.split('\n');
const lineOf = (text) => lines.findIndex((l) => l === text);
const report = { 截图目录: shots };

// ---- 1. 功能覆盖 ----
report.render = await page.evaluate((mdText) => window.MDPreview.render(mdText), sample);
const found = await page.evaluate(() => {
  const q = (s) => document.querySelectorAll('#content ' + s).length;
  return {
    行号标记: q('[data-line]'),
    Frontmatter表格: q('table.frontmatter'),
    任务复选框: q('input[type=checkbox]'),
    表格: q('table:not(.frontmatter)'),
    脚注区: q('.footnotes'),
    公式: q('.math-inline mjx-container, .math-block mjx-container'),
    Mermaid图: q('.mermaid-block svg'),
    代码着色: q('pre code [class^=hljs-]'),
    kbd: q('kbd'), sub: q('sub'), sup: q('sup'), details: q('details'),
    提示块: q('.markdown-alert'),
    本地图片已加载: Array.from(document.querySelectorAll('#content img')).filter((i) => i.complete && i.naturalWidth > 0).length,
    CJK失效的加粗保持原样: document.querySelector('#content').textContent.includes('这是**“重点”**后文'),
    HTML标签加粗生效: Array.from(document.querySelectorAll('#content strong')).some((s) => s.textContent === '“重点”'),
  };
});
report.found = found;
assert.equal(found.Frontmatter表格, 1);
assert.equal(found.任务复选框, 3);
assert.ok(found.脚注区 >= 1);
assert.ok(found.公式 >= 4, '行内 2 个、块级 1 个、math 代码块 1 个');
assert.equal(found.Mermaid图, 2);
assert.ok(found.代码着色 > 0);
assert.ok(found.kbd === 2 && found.sub === 1 && found.sup >= 1 && found.details === 1);
assert.equal(found.提示块, 2);
assert.equal(found.本地图片已加载, 1);
assert.ok(found.CJK失效的加粗保持原样 && found.HTML标签加粗生效);
await page.screenshot({ path: path.join(shots, 'light-top.png') });

// ---- 1b. 中文不做斜体 ----
const shotPair = async (locator) => {
  const italic = await locator.screenshot();
  await locator.evaluate((el) => { el.style.fontStyle = 'normal'; });
  const upright = await locator.screenshot();
  await locator.evaluate((el) => { el.style.fontStyle = ''; });
  return italic.equals(upright);
};
const formulaShots = async () => {
  const out = [];
  for (const el of await page.locator('#content .math-inline mjx-container, #content .math-block mjx-container').all()) out.push(await el.screenshot());
  return out;
};
const formulasBefore = await formulaShots();
await page.addStyleTag({ content: '.markdown-body { font-synthesis-style: auto !important; }' });
const control = await page.locator('#content em', { hasText: /^斜体$/ }).first();
const cjkWithSynthesis = await shotPair(control);
const formulasWithSynthesis = await formulaShots();
await page.evaluate(() => document.head.lastElementChild.remove());

// ---- 1c. MathJax 4：扩展按需加载、NewCM 分块字形、全部离线 ----
// v4 的 tex-svg 不像 v3 的 tex-svg-full 那样内置全部扩展，字形也拆成了按需加载的文件；
// 这些都要从包内的 vendor/mathjax 取到，不能去 CDN，也不能出错误框或退回系统字体。
const mathRequests = [];
const onMathResponse = (res) => {
  if (res.url().includes('/vendor/mathjax/')) mathRequests.push({ path: new URL(res.url()).pathname, status: res.status() });
};
const onMathRequest = (req) => {
  if (!req.url().startsWith(origin)) mathRequests.push({ path: req.url(), status: 'outside' });
};
page.on('response', onMathResponse);
page.on('request', onMathRequest);
const mathCases = [
  ['mhchem', String.raw`\ce{2H2 + O2 -> 2H2O}`],
  ['mhchem 平衡箭头', String.raw`\ce{CO2 + C <=> 2CO}`],
  ['矩阵', String.raw`\begin{pmatrix} a & b \\ c & d \end{pmatrix}`],
  ['align 编号', String.raw`\begin{align} x &= 1 \\ y &= 2 \end{align}`],
  ['mathtools dcases', String.raw`\begin{dcases} x & x > 0 \\ -x & x \le 0 \end{dcases}`],
  ['黑板体小写和数字', String.raw`\mathbb{a}\mathbb{z}\mathbb{1}`],
  ['哥特体和花体', String.raw`\mathfrak{G}\mathcal{L}\mathscr{H}`],
  ['cancel', String.raw`\cancel{x} + \bcancel{y}`],
  ['boldsymbol', String.raw`\boldsymbol{\alpha\beta}`],
  ['braket', String.raw`\braket{\phi|\psi}`],
  ['upgreek', String.raw`\upalpha\upbeta`],
  ['gensymb', String.raw`30\degree`],
  ['extpfeil', String.raw`A \xtwoheadrightarrow{f} B`],
  ['西里尔字母', String.raw`\unicode{x416}\unicode{x44F}`],
];
const blocked = String.raw`\require{setoptions}\setOptions{tags=none} x`;
const mathMd = [
  ...mathCases.flatMap(([, tex]) => ['$$', tex, '$$', '']),
  '$$', blocked, '$$', '',
].join('\n');
await page.evaluate((t) => window.MDPreview.render(t), mathMd);
const mathResult = await page.evaluate(() => Array.from(document.querySelectorAll('#content .math-block')).map((el) => ({
  rendered: !!el.querySelector('mjx-container svg'),
  error: !!el.querySelector('[data-mjx-error], mjx-merror, .math-error') || el.classList.contains('math-error'),
  // 字体里没有的字符会退成 SVG <text>，靠系统字体显示。mtext 按配置本来就用正文字体；
  // align 的编号列另有空的 <text> 占位：这两种都不算
  fallbackText: Array.from(el.querySelectorAll('mjx-container svg text'))
    .filter((t) => t.textContent.trim() && t.closest('[data-mml-node]')?.getAttribute('data-mml-node') !== 'mtext').length,
})));
page.off('response', onMathResponse);
page.off('request', onMathRequest);
const mathOk = mathResult.slice(0, mathCases.length);
const badMath = mathCases.map(([name], i) => ({ name, ...mathOk[i] })).filter((r) => !r.rendered || r.error || r.fallbackText);
const mathFailures = mathRequests.filter((r) => r.status !== 200);
const loaded = (part) => mathRequests.some((r) => r.status === 200 && r.path.includes(part));
report.mathjax4 = {
  公式: mathCases.length,
  有问题的: badMath,
  请求的资源: mathRequests.length,
  失败或越界的请求: mathFailures,
  未放行的扩展被拦住: mathResult[mathCases.length]?.error === true,
};
assert.deepEqual(badMath, [], '每个公式都应排出 SVG 路径，不出错误框、不退回系统字体');
assert.deepEqual(mathFailures, [], 'MathJax 的扩展和字形都要从包内取到');
assert.ok(loaded('/input/tex/extensions/mhchem.js'), '\\ce 应按需加载 mhchem 扩展');
assert.ok(loaded('/fonts/mathjax-mhchem-font-extension/svg.js'), '\\ce 应加载 mhchem 字形');
assert.ok(loaded('/fonts/mathjax-newcm-font/svg/dynamic/double-struck.js'), '黑板体小写应加载 NewCM 分块字形');
assert.ok(!loaded('setoptions'), '未放行的扩展不应被请求');
assert.equal(report.mathjax4.未放行的扩展被拦住, true, '\\require 未放行的扩展应报错');

await page.evaluate((t) => window.MDPreview.render(t), '*中文强调* 与 *English emphasis*，还有 <i>斜体标签</i>、<cite>引用标题</cite>。\n');
const ems = page.locator('#content em');
report.italics = {
  规则已生效: await page.evaluate(() => getComputedStyle(document.querySelector('#content em')).fontSynthesisStyle),
  em的计算样式: await page.evaluate(() => getComputedStyle(document.querySelector('#content em')).fontStyle),
  汉字斜体与正体的截图相同: await shotPair(ems.nth(0)),
  西文斜体与正体的截图相同: await shotPair(ems.nth(1)),
  i标签里的汉字截图相同: await shotPair(page.locator('#content i')),
  cite标签里的汉字截图相同: await shotPair(page.locator('#content cite')),
  对照_打开合成时汉字截图相同: cjkWithSynthesis,
  公式渲染不受影响: formulasBefore.length === formulasWithSynthesis.length
    && formulasBefore.every((b, i) => b.equals(formulasWithSynthesis[i])),
};
assert.equal(report.italics.规则已生效, 'none');
assert.equal(report.italics.汉字斜体与正体的截图相同, true, '汉字不应被推斜');
assert.equal(report.italics.西文斜体与正体的截图相同, false, '西文应该仍然是斜体');
assert.equal(report.italics.i标签里的汉字截图相同, true);
assert.equal(report.italics.cite标签里的汉字截图相同, true);
assert.equal(report.italics.公式渲染不受影响, true);
await page.evaluate((mdText) => window.MDPreview.render(mdText), sample);
await page.waitForFunction(() => document.querySelectorAll('#content .mermaid-block svg').length === 2);

// ---- 2. 滚动同步 ----
const target = lineOf('## Mermaid');
assert.ok(target > 0);
const sync = await page.evaluate(async (line) => {
  window.MDPreview.scrollToLine(line);
  await new Promise((r) => setTimeout(r, 300));
  const heading = Array.from(document.querySelectorAll('h2')).find((h) => h.textContent.trim() === 'Mermaid');
  const exact = { headingTop: heading.getBoundingClientRect().top, back: window.MDPreview.topLine() };
  window.MDPreview.scrollToLine(line + 0.5);
  await new Promise((r) => setTimeout(r, 300));
  return { exact, halfBack: window.MDPreview.topLine() };
}, target);
report.scrollSync = {
  目标行: target,
  标题距视口顶部像素: +sync.exact.headingTop.toFixed(2),
  反查行号: +sync.exact.back.toFixed(3),
  半行反查: +sync.halfBack.toFixed(3),
};
assert.ok(Math.abs(sync.exact.headingTop) < 1.5, '标题应贴在视口顶部');
// WebKit 会把滚动位置取整，反查会差零点零几行（2026-12-12 在 Mac 上实测差 0.068 行），容差放到 0.1 行。
assert.ok(Math.abs(sync.exact.back - target) < 0.1, '反查应回到同一行');
assert.ok(Math.abs(sync.halfBack - (target + 0.5)) < 0.1, '带小数的行号应能往返');

// ---- 2a. 从大纲跳到的标题弹一下 ----
// 气泡盖在标题原处、只有字那么宽，过后自己收掉；弹着的时候不动排版，也不算正文里的一行
const flashed = await page.evaluate(async (line) => {
  const heading = Array.from(document.querySelectorAll('h2')).find((h) => h.textContent.trim() === 'Mermaid');
  const snapshot = () => JSON.stringify([
    window.scrollY, document.documentElement.scrollHeight, window.MDPreview.topLine(), document.querySelectorAll('[data-line]').length,
    ...Array.from(document.querySelectorAll('#content > :not(.heading-flash)'), (el) => el.getBoundingClientRect().top),
  ]);
  const bubbles = () => document.querySelectorAll('.heading-flash');
  const before = snapshot();
  window.MDPreview.flashHeading(line + 1);
  const notHeading = bubbles().length;
  window.MDPreview.flashHeading(line);
  window.MDPreview.flashHeading(line);
  const [bubble] = bubbles(), count = bubbles().length, first = bubble.getBoundingClientRect();
  await new Promise((r) => setTimeout(r, 300));
  const during = snapshot(), rest = bubble.getBoundingClientRect(), box = heading.getBoundingClientRect();
  const range = document.createRange();
  range.selectNodeContents(heading);
  const words = range.getBoundingClientRect(), inner = document.createRange();
  inner.selectNodeContents(bubble);
  const copy = inner.getBoundingClientRect();
  const color = getComputedStyle(bubble).backgroundColor;
  await new Promise((r) => setTimeout(r, 700));
  return {
    notHeading, count, text: bubble.textContent.trim(), color, scale: first.width / rest.width, width: rest.width, headingWidth: box.width,
    offset: Math.max(Math.abs(copy.left - words.left), Math.abs(copy.top - words.top), Math.abs(copy.width - words.width)),
    steady: during === before && snapshot() === before, left: bubbles().length,
  };
}, target);
report.headingFlash = flashed;
assert.equal(flashed.notHeading, 0, '不是标题的行不弹');
assert.equal(flashed.count, 1, '接连跳两次只留一个气泡');
assert.equal(flashed.text, 'Mermaid');
assert.equal(flashed.color, 'rgb(255, 224, 0)');
assert.ok(flashed.scale > 1.1 && flashed.scale <= 1.21, `应从 1.2 倍缩回来（实际 ${flashed.scale}）`);
assert.ok(flashed.offset < 1, `气泡里的字应压在标题原来的字上（差 ${flashed.offset}）`);
assert.ok(flashed.width < flashed.headingWidth / 2, '气泡只有字那么宽');
assert.ok(flashed.steady, '弹的时候正文不挪、滚动位置和行号不变');
assert.equal(flashed.left, 0, '过后自己收掉');

// ---- 2b. 换了宽度留在原来那一行 ----
// 转屏、拉窄拉宽换的是窗口宽度，iPad 开关边栏换的是左边的留白，换行都会变。来回换几次都停在原处；
// 自己滚回去的不能当成人滚的报给原生端（App 的桥接脚本按 ignoreScrollUntil 认）。
const wrapping = Array.from({ length: 200 }, (_, i) => `第${i}段。${'换了宽度以后换行会变，同一段在横屏、竖屏里各占几行都不一样。'.repeat(3)}\n`).join('\n');
const settledLine = () => page.evaluate(() => new Promise((r) => setTimeout(r, 350)).then(() => window.MDPreview.topLine()));
const setLeft = (left) => page.evaluate((l) => window.MDPreview.setContentInsets(0, 0, 0, l, 0), left);
const viewport = page.viewportSize();
await setLeft(0);
await page.evaluate((t) => window.MDPreview.render(t, { line: 200 }), wrapping);
await settledLine();
await page.evaluate(() => {
  window.__reported = 0;
  window.addEventListener('scroll', () => {
    if (Date.now() >= Number(document.documentElement.dataset.ignoreScrollUntil || 0)) window.__reported += 1;
  });
});
const afterResize = [];
for (const width of [440, 956, 478, 834]) {
  await page.setViewportSize({ width, height: 800 });
  afterResize.push(+(await settledLine()).toFixed(2));
}
const afterInset = [];
for (const left of [320, 0, 320, 0]) {
  await setLeft(left);
  afterInset.push(+(await settledLine()).toFixed(2));
}
// 停在文末附近再变宽：文稿变矮，系统会把滚动位置往回挪，那一下也不能算人滚的
await page.setViewportSize({ width: 440, height: 800 });
await page.evaluate(() => window.MDPreview.scrollToLine(380));
const nearEnd = [await settledLine()];
for (const width of [956, 440, 834]) {
  await page.setViewportSize({ width, height: 800 });
  nearEnd.push(+(await settledLine()).toFixed(2));
}
await page.evaluate(() => window.MDPreview.scrollToLine(200));
await settledLine();
const reported = await page.evaluate(() => window.__reported);
// 人滚到别处再换：留的是人滚到的那一行。先在够宽的窗口里开一次边栏，正文只平移不换行，这以后滚的也要记得住
await page.setViewportSize({ width: 1400, height: 800 });
await setLeft(320);
await settledLine();
await page.evaluate(() => window.scrollBy(0, 3000));
const scrolledTo = await settledLine();
await page.setViewportSize({ width: 440, height: 800 });
const afterScroll = await settledLine();
report.keepsLine = { 换窗口宽度: afterResize.join(' '), 换左边留白: afterInset.join(' '), 文末附近: nearEnd.join(' '), 当成人滚的次数: reported, 人滚到: +scrolledTo.toFixed(2), 再换宽度: +afterScroll.toFixed(2) };
for (const line of [...afterResize, ...afterInset]) assert.ok(Math.abs(line - 200) < 0.5, `换宽以后应停在第200行，实际${line}`);
for (const line of nearEnd) assert.ok(Math.abs(line - 380) < 0.5, `换宽以后应停在第380行，实际${line}`);
assert.equal(reported, 0, '自己滚回去的、系统挪的都不能当成人滚的');
assert.ok(scrolledTo > 220);
assert.ok(Math.abs(afterScroll - scrolledTo) < 0.5, '应留在人滚到的那一行');
await setLeft(0);

// 停在哪儿都行，记下那一行再滚回去，一个像素都不挪：离开一页再回来时，盖着的画面撤掉才看不出来
const moved = await page.evaluate(async () => {
  const nextFrame = () => new Promise((r) => requestAnimationFrame(() => r()));
  const wrong = [];
  for (let y = 0; y < 1500; y += 13) {
    window.scrollTo(0, y);
    await nextFrame();
    const line = window.MDPreview.topLine();
    window.scrollTo(0, 3000);
    window.MDPreview.scrollToLine(line);
    if (window.scrollY !== y) wrong.push(`${y}→${window.scrollY}`);
  }
  return wrong;
});
report.来回换算挪了位 = moved.length;
assert.deepEqual(moved, []);

// ---- 2c. 汉字排成网格 ----
// 左对齐的中文两边都齐，也一样宽：离看得见的两边至少 16px，再多一个字就放不下。夹着标点的行也排满，只有下一个字是标点的行才少一个字
// （标点不能放在行首）。列表里的字，右边和正文对齐。各种宽度、字号、两侧留白都一样。
const plainHan = '斟酌是一款原生的写作编辑器'.repeat(20);
const prose = '写作时先把想到的记下来，长短不必计较；写完再回头看，哪里啰唆就删掉，哪里含糊就补上一句。改到自己读着顺了，再给别人看，别人停下来的地方，多半没写清楚。'.repeat(3);
await page.evaluate((t) => window.MDPreview.render(t), `${plainHan}\n\n${prose}\n\n- ${plainHan}\n`);
const gridRows = (size) => page.evaluate((px) => {
  window.MDPreview.setFontSize(px);
  return [...document.querySelectorAll('#content > p, #content li')].map((el) => {
    const node = document.createTreeWalker(el, NodeFilter.SHOW_TEXT).nextNode();
    const range = document.createRange();
    const rows = [];
    for (let i = 0; i < node.length; i++) {
      range.setStart(node, i);
      range.setEnd(node, i + 1);
      const box = range.getBoundingClientRect();
      const row = rows.at(-1);
      if (!row || box.top > row.top + 5) rows.push({ start: i, count: 1, top: box.top, left: box.left, right: box.right });
      else { row.count += 1; row.right = box.right; }
    }
    return rows.slice(0, -1); // 段末那一行本来就不满
  });
}, size);
const gridReport = [];
// 最后几个是设置里的「正文宽度」：窄、宽、铺满。窗口比它窄时照样只离两边16px，不给就是默认的那一档
for (const [width, left, right, limit = 690] of [
  [320, 0, 0], [375, 0, 0], [390, 0, 0], [402, 0, 0], [440, 0, 0], [812, 50, 50], [834, 320, 0], [1194, 0, 0],
  [440, 0, 0, 590], [834, 0, 0, 590], [1194, 320, 0, 810], [1366, 0, 0, 1990],
]) {
  await page.setViewportSize({ width, height: 800 });
  await page.evaluate(([l, r, m]) => {
    if (m !== 690) window.MDPreview.setMaxTextWidth(m);
    window.MDPreview.setContentInsets(0, 0, 0, l, r);
  }, [left, right, limit]);
  for (const size of [13, 17, 21, 25]) {
    const [plain, mixed, list] = await gridRows(size);
    const what = `宽${width}，留白${left}和${right}，最宽${limit}，字号${size}`;
    const count = plain[0].count;
    const han = (plain[0].right - plain[0].left) / count;
    const visible = width - left - right;
    const room = Math.min(visible - 32, limit);
    gridReport.push(count);
    assert.ok(plain.length > 1 && list.length > 1, what);
    assert.ok(count * han <= room + 0.5 && (count + 1) * han > room, `${what}：一行${count}个字，不是放得下的那么多`);
    for (const row of plain) {
      assert.equal(row.count, count, `${what}：每行一样多`);
      assert.ok(Math.abs((row.left - left) - (width - right - row.right)) <= 1, `${what}：左边空${row.left - left}，右边空${width - right - row.right}`);
    }
    for (const row of mixed) {
      const isBeforeMark = '，。；'.includes(prose[row.start + count]);
      assert.equal(row.count, isBeforeMark ? count - 1 : count, `${what}：第${row.start}个字起的那一行`);
    }
    for (const row of list) assert.ok(Math.abs(row.right - plain[0].right) <= 1, `${what}：列表的右边差${row.right - plain[0].right}`);
  }
}
report.每行几个字 = gridReport.join(' ');
await page.evaluate(() => { window.MDPreview.setFontSize(16); window.MDPreview.setMaxTextWidth(690); window.MDPreview.setContentInsets(0, 0, 0, 0, 0); });
await page.setViewportSize(viewport);

// ---- 2d. 深色的表格 ----
// 深色的线和底是半透明的，叠两层就更亮：外框和里面的线要一样亮，YAML头左边那一列隔行也一样亮。空的单元格、整行空的也算。
await page.emulateMedia({ colorScheme: 'dark' });
await page.evaluate((t) => window.MDPreview.render(t), '---\na: 1\nb:\nc: 2\n---\n\n| 甲 | |\n| --- | --- |\n| | |\n| | 乙 |\n');
const tableShot = (await page.locator('#content').screenshot()).toString('base64');
const tableCells = await page.evaluate(() => {
  const origin = document.getElementById('content').getBoundingClientRect();
  return [...document.querySelectorAll('#content table')].map((table) => [...table.rows].map((row) => [...row.cells].map((cell) => {
    const box = cell.getBoundingClientRect();
    return [box.left - origin.left, box.top - origin.top, box.right - origin.left, box.bottom - origin.top];
  })));
});
const pixels = await browser.newPage();
const tableColors = await pixels.evaluate(async ([png, tables]) => {
  const image = new Image();
  image.src = `data:image/png;base64,${png}`;
  await image.decode();
  const canvas = Object.assign(document.createElement('canvas'), { width: image.width, height: image.height });
  const context = canvas.getContext('2d');
  context.drawImage(image, 0, 0);
  // 横着、竖着穿过一格的正中，它四条边上最亮的那个点就是线；格子里靠左下的角上没有字，是底色
  const brightest = (x, y, w, h) => {
    const { data } = context.getImageData(Math.round(x), Math.round(y), w, h);
    let most = 0;
    for (let i = 0; i < data.length; i += 4) most = Math.max(most, data[i] * data[i + 3] / 255);
    return Math.round(most);
  };
  return tables.map((rows) => rows.map((cells) => cells.map(([l, t, r, b]) => ({
    lines: [brightest(l - 2, t + 4, 4, 1), brightest(r - 2, t + 4, 4, 1), brightest(l + 4, t - 2, 1, 4), brightest(l + 4, b - 2, 1, 4)],
    fill: brightest(l + 4, b - 4, 1, 1),
  }))));
}, [tableShot, tableCells]);
await pixels.close();
// 线底下垫着这一行的底色，差几级看不出来；叠两层会差三十多级
const lineLevels = tableColors.flat(2).flatMap((cell) => cell.lines);
report.深色表格的线 = `${Math.min(...lineLevels)}～${Math.max(...lineLevels)}`;
assert.ok(tableColors.flat(2).every((cell) => Math.min(...cell.lines) - cell.fill > 15), '每一边都要有线');
assert.ok(Math.max(...lineLevels) - Math.min(...lineLevels) <= 20, `里外的线要一样亮：${JSON.stringify(tableColors)}`);
const headFills = tableColors[0].map((row) => row[0].fill);
assert.ok(headFills[0] > 5 && headFills.every((fill) => Math.abs(fill - headFills[0]) <= 1), `YAML头左边那一列要一样亮：${headFills}`);
await page.emulateMedia({ colorScheme: 'light' });

// ---- 2e. 编号列表照最长的编号留宽窄 ----
// 编号靠右，同一个列表里各项的正文在同一条竖线上。一位、两位数左边空两个汉字，再长就加宽，仍是整数个字，编号一点也不伸到正文左边界外面。
// 每个列表后面是左边该空几个字，从外到里
const numberedLists = [
  ['1. 甲\n2. 乙', 2], ['8. 甲\n9. 乙\n10. 丙\n11. 丁', 2], ['98. 甲\n99. 乙\n100. 丙\n101. 丁', 3], ['99998. 甲\n99999. 乙', 4], ['99) 甲\n100) 乙', 3],
  ['<ol start="999"><li>甲</li><li>乙</li></ol>', 4], ['<ol><li>甲</li><li value="123">乙</li><li>丙</li></ol>', 3], // 单项改了号的，后面接着数
  ['100. 甲\n     1. 乙\n     2. 丙', 3, 2], ['1. 甲\n\n   99. 乙\n   100. 丙', 2, 3], ['- 甲\n\n  100. 乙', 3], ['1. [ ] 甲\n2. [x] 乙', 2],
];
await page.setViewportSize({ width: 390, height: 3200 });
await page.evaluate((t) => window.MDPreview.render(t), `${numberedLists.map(([text]) => text).join('\n\n正文\n\n')}\n\n脚注[^1]\n\n[^1]: 注\n`);
assert.equal(await page.evaluate(() => getComputedStyle(document.querySelector('#content li'), '::marker').fontVariantNumeric), 'tabular-nums',
  'WebKit给编号用的是等宽数字，点号才对得齐。哪天不是了，要在样式表里写明');
const spacesOfLists = numberedLists.flatMap(([, ...spaces]) => spaces);
for (const size of [11, 13, 17, 21, 25, 32]) {
  const { lists, left, footnotes } = await page.evaluate((px) => {
    window.MDPreview.setFontSize(px);
    const han = parseFloat(document.documentElement.style.getPropertyValue('--mdmde-han-width'));
    const textLeft = (item) => {
      const range = document.createRange();
      range.setStart(document.createTreeWalker(item, NodeFilter.SHOW_TEXT, (node) => (node.data.trim() ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP)).nextNode(), 0);
      range.setEnd(range.startContainer, 1);
      return range.getBoundingClientRect().left;
    };
    return {
      lists: [...document.querySelectorAll('#content ol:not(.footnotes ol)')].map((list) => ({
        spaces: parseFloat(getComputedStyle(list).paddingLeft) / han, text: [...list.children].map((item) => textLeft(item) - list.getBoundingClientRect().left),
        isTask: list.matches('.contains-task-list'), han,
      })),
      left: Math.floor(document.querySelector('#content ol').getBoundingClientRect().left),
      footnotes: getComputedStyle(document.querySelector('#content .footnotes ol')).paddingLeft,
    };
  }, size);
  assert.deepEqual(lists.map((list) => +list.spaces.toFixed(2)), spacesOfLists, `字号${size}：每个列表左边空几个字`);
  for (const { text, spaces, han, isTask } of lists) {
    // 待办的字前面有方框，不正好在线上，但每一项一样
    const line = isTask ? text[0] : spaces * han;
    for (const x of text) assert.ok(Math.abs(x - line) < 0.1, `字号${size}：正文离列表左边${text}，应为${line}`);
  }
  assert.equal(footnotes, '16px', '脚注照GitHub的样子，不跟着变');
  // 把编号藏起来前后比：左边界外面一个像素都不变，里面的变了（不然等于没比）
  const strips = async () => [await page.screenshot({ clip: { x: 0, y: 0, width: left, height: 3200 } }), await page.screenshot({ clip: { x: left, y: 0, width: 60, height: 3200 } })];
  const shown = await strips();
  const noNumbers = await page.addStyleTag({ content: '#content li::marker { color: transparent; }' });
  const hidden = await strips();
  await noNumbers.evaluate((style) => style.remove());
  assert.ok(shown[0].equals(hidden[0]), `字号${size}：编号伸到正文左边界外面了`);
  assert.ok(!shown[1].equals(hidden[1]), `字号${size}：没有比到编号`);
}
report.编号列表左边空几个字 = spacesOfLists.join(' ');
await page.evaluate(() => window.MDPreview.setFontSize(16));
await page.setViewportSize(viewport);

// ---- 2f. 中西文间距和编辑区一样 ----
// 每句话画出来，字比没有间距时各往右挪了多少。对照是同一份结构、间距清零；要重新放一遍，排过以后再关掉，WebKit 自带的还留着
const shiftsOf = (sources) => page.evaluate(async (paragraphs) => {
  const content = document.getElementById('content');
  const range = document.createRange();
  const measure = () => [...content.querySelectorAll('p')].map((p) => {
    const left = p.getBoundingClientRect().left;
    const walker = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
    const places = []; // [位置, 是不是一截字的开头, 看不看得见]。一截字中间的位置，WebKit 只给到整数像素
    let end = left;
    while (walker.nextNode()) {
      const text = walker.currentNode;
      range.selectNodeContents(text);
      const whole = range.getBoundingClientRect();
      for (let i = 0; i < text.length; i++) {
        range.setStart(text, i);
        range.setEnd(text, i + 1);
        places.push([(i ? range.getBoundingClientRect() : whole).left - left, !i, !/\p{Cf}/u.test(text.data[i])]);
      }
      end = whole.right;
    }
    return { places, end: end - left };
  });
  content.style.whiteSpace = 'nowrap';
  await window.MDPreview.render(paragraphs);
  const spaced = measure();
  const none = document.createElement('style');
  none.textContent = '.autospace-gap { margin: 0 !important; letter-spacing: 0 !important } #content, #content * { text-autospace: no-autospace !important }';
  document.head.append(none);
  content.innerHTML = content.innerHTML;
  const bare = measure();
  none.remove();
  content.style.whiteSpace = '';
  return spaced.map(({ places, end }, i) => ({
    shifts: places.map(([x, ...rest], j) => [x - bare[i].places[j][0], ...rest]), total: end - bare[i].end,
  }));
}, sources.map((source) => `<p>${source}</p>`).join('\n\n'));
// gaps 是 [后面那个字的位置, 千分之几的字号]
async function assertGaps(cases) {
  const measured = await shiftsOf(cases.map(({ source }) => source));
  assert.equal(measured.length, cases.length);
  cases.forEach(({ source, gaps }, i) => {
    const { shifts, total } = measured[i];
    const expected = new Map(gaps.map(([at, size]) => [at, size / 1000 * 16]));
    // WebKit 自带的按汉字的宽度算，每处差不到百分之几个像素，假名差一点点
    const slack = 0.25 + gaps.length * 0.16;
    let sum = 0;
    shifts.forEach(([shift, isStart, isVisible], at) => {
      const before = sum;
      sum += expected.get(at) ?? 0;
      const isRight = isStart ? Math.abs(shift - sum) < slack : shift > before - 1.1 - slack && shift < sum + 1.1 + slack;
      assert.ok(isRight || !isVisible, `${source}：第 ${at} 个字挪了 ${shift.toFixed(2)}，应当是 ${sum.toFixed(2)}`);
    });
    assert.ok(Math.abs(total - sum) < slack, `${source}：一共多出 ${total.toFixed(2)}，应当是 ${sum.toFixed(2)}`);
  });
  return cases.length;
}
// 答案是系统给编辑区排的（scripts/gen-autospace-table.mjs）。标签怎么套都不影响：不套、每个字各套一层、在每一处切开套链接
const chars = (list) => list.map((char) => `&#${char.codePointAt(0)};`).join('');
report.间距对照 = await assertGaps(JSON.parse(fs.readFileSync(new URL('autospace.json', import.meta.url), 'utf8')).filter(([text]) => text)
  .flatMap(([text, gaps]) => {
    const all = [...text];
    const ways = [chars(all), all.map((char) => `<b>${chars([char])}</b>`).join('')];
    for (let i = 1; i < all.length; i++) {
      ways.push(`${chars(all.slice(0, i))}<a href="#x"><em>${chars(all.slice(i))}</em></a>`, `<strong><a href="#x">${chars(all.slice(0, i))}</a></strong>${chars(all.slice(i))}`);
    }
    return ways.map((source) => ({ source, gaps }));
  }));
// 代码、按键整块算一个西文字，不管写的是什么，间距都在底色外面；换行、图片隔开的不算挨着
await assertGaps([
  ['用<code>Swift</code>写', [1, 125], [6, 125]], ['用<code>-f</code>参数', [1, 125], [3, 125]], ['点<code>设置</code>按钮', [1, 125], [3, 125]],
  ['按<kbd>⌘</kbd><kbd>B</kbd>键', [1, 125], [3, 125]], ['看<a href="#x"><code>#</code></a>的', [1, 125], [2, 125]],
  ['<del>价100元(甲)<b>A</b>的</del>后', [1, 125], [4, 125], [5, 125], [9, 125]], ['用了<code>A</code>，<code>B</code>，'], ['use <code>中A中</code>now'], ['甲<img src="assets/sample.svg" width="9">A'],
].map(([source, ...gaps]) => ({ source, gaps })));
const spacing = await page.evaluate(async () => {
  const content = document.getElementById('content');
  const range = document.createRange();
  const out = {};
  // 旁白一句话念一次：间距不能是伪元素画的，它会在那里断开；链接里的字不拆，非拆不可的要标成一整段
  await window.MDPreview.render('参见[GitHub的写作指南](#x)，用**Swift**写。\n\n甲<br>A\n\n<a href="#x">A</a><br>甲\n\n[涨100%的原因](#x)');
  const links = content.querySelectorAll('a');
  out.链接里 = [links[0].innerHTML, [...links[2].children].map((el) => `${el.getAttribute('role')} ${el.textContent}`).join()];
  out.伪元素 = [...content.querySelectorAll('.autospace-gap')].map((gap) => getComputedStyle(gap, '::before').content);
  out.换行前后 = [...content.querySelectorAll('p')].slice(1, 3).map((p) => p.querySelectorAll('[class*=autospace]').length);
  // 提示块的标题是弹性布局，字拆开以后还得是一栏（另一栏是图标）
  const title = document.createElement('div');
  title.innerHTML = window.MDPreview.toHtml('> [!NOTE] 涨了100%的(甲)方案\n> 正文');
  await window.MDPreview.render('> [!NOTE] 涨了100%的(甲)方案\n> 正文');
  out.标题的栏数 = [title, content].map((el) => el.querySelector('.markdown-alert-title').childNodes.length).join();
  // 不在段落里的也一样加，公式前后不加
  out.别处 = {};
  for (const source of ['## 用Swift写', '| 用Swift写 | 涨5%的 |\n| --- | --- |', '旧~~A~~新', '上<sup>B</sup>标', '设$x$为']) {
    await window.MDPreview.render(source);
    out.别处[source] = ['.autospace', '.autospace-gap'].map((name) => content.querySelectorAll(name).length).join();
  }
  // 删除线、链接的下划线不能在每处间距断开：线只画在字上，所以间距要算在前一个字里
  await window.MDPreview.render('~~原价100元，用**Swift**写的~~，看[涨5%的](#x)');
  out.画线的字 = [...content.querySelectorAll('.autospace-gap')].map((gap) => gap.textContent).join();
  await window.MDPreview.render('参见[GitHub的写作指南](#x)，用**Swift**写。');
  // 拷贝、查找到的字和原来一样
  getSelection().selectAllChildren(content.querySelector('p'));
  out.拷贝 = getSelection().toString().trim();
  getSelection().removeAllRanges();
  out.找得到 = window.find('用Swift写');
  getSelection().removeAllRanges();
  // 每行从哪个字开始、离左边多远
  const lineStarts = (p) => {
    const walker = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
    const starts = [];
    let bottom = -Infinity;
    for (let at = 0; walker.nextNode();) {
      for (let i = 0; i < walker.currentNode.length; i++, at++) {
        range.setStart(walker.currentNode, i);
        range.setEnd(walker.currentNode, i + 1);
        const box = range.getBoundingClientRect();
        if (box.top > bottom - 5) starts.push([at, Math.round(box.left - p.getBoundingClientRect().left)]);
        bottom = Math.max(bottom, box.bottom);
      }
    }
    return starts;
  };
  await window.MDPreview.render('中文中文<a href="#x">English</a>中文(中)文2月3日用**A**和~~B~~中文中文100%的中文');
  const paragraph = content.querySelector('p');
  out.行首缩进 = 0;
  for (let width = 60; width < 300; width += 3) {
    paragraph.style.width = `${width}px`;
    out.行首缩进 += lineStarts(paragraph).filter(([, left]) => left).length;
  }
  // 汉字正好排满一行、后面接着链接：行尾那一点间距不能把最后一个字挤下去，列表里也一样
  const style = getComputedStyle(content);
  const han = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--mdmde-han-width'));
  const fits = Math.round((content.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)) / han);
  const full = (count) => `${'国'.repeat(count)}[Swift](#x)写的${'国'.repeat(count)}`;
  await window.MDPreview.render(`${full(fits)}\n\n#### ${full(fits)}\n\n- ${full(fits - 2)}\n  - ${full(fits - 4)}\n\n1. 甲\n\n   ${full(fits - 2)}`);
  const second = [...content.querySelectorAll('p, h4, li')].filter((el) => el.firstChild.textContent.startsWith('国')).map((el) => lineStarts(el)[1][0]);
  out.排满的行 = second.join() === [fits, fits, fits - 2, fits - 4, fits - 2].join() ? '不缺' : `${second}，应当是 ${fits}`;
  // 右边为它多留了一份，看得见边的块要收回去：放在哪一层都和文字的右边对齐
  const boxes = `***\n\n# 题\n\n\`\`\`\n甲\n\`\`\`\n\n| ${'宽'.repeat(2 * fits)} |\n| --- |`;
  const indented = (width) => boxes.replace(/^(?=.)/gm, ' '.repeat(width));
  await window.MDPreview.render(`${boxes}\n\n- 甲\n\n${indented(2)}\n\n<div align="center">\n\n${boxes}\n\n</div>\n\n甲[^1]\n\n[^1]: 甲\n\n${indented(4)}`);
  const edges = [...content.querySelectorAll('hr, h1, pre, table, .footnotes')].map((el) => el.getBoundingClientRect().right);
  const textEnd = content.getBoundingClientRect().left + parseFloat(style.paddingLeft) + fits * han;
  out.右边没对齐 = [edges.length, edges.filter((edge) => Math.abs(edge - textEnd) > 1).length];
  return out;
});
assert.deepEqual(spacing, {
  链接里: ['GitHub的写作指南', 'text 涨100%的原因'], 伪元素: Array(5).fill('none'), 换行前后: [0, 0], 标题的栏数: '2,2',
  别处: { '## 用Swift写': '1,0', '| 用Swift写 | 涨5%的 |\n| --- | --- |': '1,2', '旧~~A~~新': '0,2', '上<sup>B</sup>标': '0,2', '设$x$为': '0,0' }, 画线的字: '价,0,用,t,涨,%', 拷贝: '参见GitHub的写作指南，用Swift写。', 找得到: true, 行首缩进: 0, 排满的行: '不缺', 右边没对齐: [18, 0],
});
// 一段里有两万个加粗也不能卡住：每放一处都从头数一遍的话要二十几秒，现在一秒左右
const crowded = await page.evaluate(async () => {
  const started = performance.now();
  await window.MDPreview.render(`<p>${'用<b>Swift</b>写第1个'.repeat(20000)}</p>`);
  return performance.now() - started;
});
assert.ok(crowded < 10_000, `两万个加粗用了 ${Math.round(crowded)} 毫秒`);

// ---- 2g. 表格的列对齐和 GitHub 一样 ----
// 每条是 [源码, GitHub 的回答]，回答是它的 Markdown 接口（mode: gfm）给的，只抄单元格：写了对齐的列每一格都带 align，缺的格子也带；没写的什么都不带；
// 标签里自己写的 style 去掉，align 留着。画出来的也照它，没写的还是正文格靠行首、表头居中（列表里的跟着列表项靠左，不在这里比）
const tableStart = lineOf('| :--- | :---: | ---: |') - 1;
const alignedTables = [
  [lines.slice(tableStart, tableStart + 5).join('\n'), '<th align="left">功能</th><th align="center">状态</th><th align="right">备注</th>'
    + '<td align="left">脚注</td><td align="center">支持</td><td align="right">见下文</td><td align="left">数学公式</td><td align="center">支持</td><td align="right">KaTeX</td>'
    + '<td align="left">流程图</td><td align="center">支持</td><td align="right">Mermaid</td>'],
  ['| 左 | 中 | 右 | 无 |\n| :-- | :-: | --: | --- |\n| 1 | 2 | 3 | 4 |\n| 5 |', '<th align="left">左</th><th align="center">中</th><th align="right">右</th><th>无</th>'
    + '<td align="left">1</td><td align="center">2</td><td align="right">3</td><td>4</td><td align="left">5</td><td align="center"></td><td align="right"></td><td></td>'],
  ['> - | 甲 | 乙 |\n>   | --: | :-: |\n>   | 1 | 2 |', '<th align="right">甲</th><th align="center">乙</th><td align="right">1</td><td align="center">2</td>'],
  ['<table><tr><th style="text-align:right">甲</th><td style="text-align:center">乙</td><td align="right">丙</td></tr></table>', '<th>甲</th><td>乙</td><td align="right">丙</td>'],
];
for (const [source, github] of alignedTables) {
  const cells = await page.evaluate(async (text) => {
    await window.MDPreview.render(text);
    return [...document.querySelectorAll('#content :is(th, td)')].map((cell) => [cell.outerHTML, getComputedStyle(cell).textAlign.replace('-webkit-', '')]);
  }, source);
  assert.equal(cells.map(([html]) => html).join(''), github, `${source}：单元格应和 GitHub 一样`);
  assert.deepEqual(cells.map(([, drawn]) => drawn), [...github.matchAll(/<(t[hd])(?: align="(\w+)")?>/g)].map(([, tag, align]) => align ?? { th: 'center', td: 'start' }[tag]), `${source}：画出来的对齐`);
}
await page.evaluate((md) => window.MDPreview.render(md), sample);

// ---- 3. 过滤与安全加固回归测试 ----
const hostile = [
  '# 安全过滤测试',
  '',
  '<script>window.__xss = 1</script>',
  '<img src="x" onerror="window.__xss = 2">',
  '<a href="javascript:window.__xss=3">点我</a>',
  '<iframe src="https://example.com"></iframe>',
  '<div style="position:fixed;inset:0;z-index:9999">伪装遮罩</div>',
  '<input type="password" placeholder="输入密码"><button>登录</button><select><option>A</option></select><textarea>t</textarea>',
  '<video src="a.mp4" autoplay controls></video>',
  '<map name="m"><area shape="rect" coords="0,0,50,50" href="https://evil.example/area"></map>',
  '<svg><a xlink:href="https://evil.example/svg"><rect width="10" height="10"/></a></svg>',
  '<img src="https://tracker.example/pixel.png" alt="remote">',
  '<img src="http://tracker.example/pixel.png" alt="insecure">',
  '公式安全：$\\href{javascript:alert(1)}{点}$ 与 $\\style{color:red}{x}$',
  '',
  '- [x] 合法任务复选框',
  '<kbd>保留</kbd>',
].join('\n');

phase = '过滤测试';
const remoteRequests = [];
const onRemoteRequest = (req) => {
  if (/^https?:/.test(req.url()) && !req.url().startsWith(origin)) remoteRequests.push(req.url());
};
page.on('request', onRemoteRequest);
await page.evaluate((t) => window.MDPreview.render(t), hostile);
await page.waitForTimeout(300);
page.off('request', onRemoteRequest);
const safety = await page.evaluate(() => ({
  xss: window.__xss === undefined ? '未执行' : '被执行：' + window.__xss,
  script: document.querySelectorAll('#content script').length,
  iframe: document.querySelectorAll('#content iframe').length,
  onerror: document.querySelectorAll('#content [onerror]').length,
  styleAttr: document.querySelectorAll('#content [style]').length,
  passwordInput: document.querySelectorAll('#content input:not(.task-list-item-checkbox)').length,
  taskCheckbox: document.querySelectorAll('#content input.task-list-item-checkbox').length,
  formControls: document.querySelectorAll('#content button, #content select, #content textarea').length,
  autoplayAttr: document.querySelectorAll('#content [autoplay]').length,
  javascriptLinks: Array.from(document.querySelectorAll('#content a')).filter((a) => /^javascript:/i.test(a.getAttribute('href') || '')).length,
  mathSafeHref: document.querySelectorAll('#content a[href^="javascript:"]').length,
  kbd: document.querySelectorAll('#content kbd').length,
}));
report.safety = { ...safety, remoteRequests };
assert.equal(safety.xss, '未执行');
assert.equal(safety.script, 0);
assert.equal(safety.iframe, 0);
assert.equal(safety.onerror, 0);
assert.equal(safety.styleAttr, 0, 'style 属性必须被剥离');
assert.equal(safety.passwordInput, 0, '非任务复选框 input 必须被剥离');
assert.equal(safety.taskCheckbox, 1, '合法任务复选框应保留');
assert.equal(safety.formControls, 0, 'button/select/textarea 必须被剥离');
assert.equal(safety.autoplayAttr, 0, 'autoplay 属性必须被剥离');
assert.equal(safety.javascriptLinks, 0);
assert.equal(safety.mathSafeHref, 0, 'MathJax safe 应拦截 javascript: href');
assert.equal(safety.kbd, 1);
assert.deepEqual(remoteRequests, [], '默认的内容安全策略不许连外面，https、http都一样');

// 拦截 <area> 和 SVG xlink:href 点击（不能导致页面导航离开 index.html）
const urlBeforeClick = page.url();
await page.evaluate(() => {
  const area = document.querySelector('#content area');
  if (area) area.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
  const svgA = document.querySelector('#content svg a');
  if (svgA) svgA.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
});
await page.waitForTimeout(100);
assert.equal(page.url(), urlBeforeClick, '点击 <area> 或 SVG <a> 不得触发导航');

// 斟酌自己的地址（写全的路径、设置）只在链接里放行，图片、音视频、SVG 的照样去掉。大小写写错、少了斜杠的留着，点了由 App 说明；别的协议去掉
const addresses = [
  ['[甲](iCloud://笔记/甲.md#节)', 'iCloud://笔记/甲.md#节'],
  ['[甲](<Local://我的 笔记/a (1) #2?.md>)', 'Local://我的 笔记/a (1) #2?.md'],
  ['<External://资料/手册.md>', 'External://资料/手册.md'],
  ['[设置][标签]\n\n[标签]: Settings://附件/斟酌笔记（iCloud工作区）', 'Settings://附件/斟酌笔记（iCloud工作区）'],
  ['[小写](icloud://笔记/甲.md)', 'icloud://笔记/甲.md'],
  // 照网址拆主机名的话，开头的 @、整个括着的方括号会丢掉，指到别的文件夹去
  ['[甲](iCloud://@收件箱/甲.md)', 'iCloud://@收件箱/甲.md'],
  ['<Local://[归档]/甲.md>', 'Local://[归档]/甲.md'],
  // 名字里有冒号的相对地址也一样
  ['[甲](12:@张三.md)', '12:@张三.md'],
  ['[甲](12:[草稿]/甲.md)', '12:[草稿]/甲.md'],
  ['[甲](2026-12-27T12:12.md#一)', '2026-12-27T12:12.md#一'],
  ['![图](12:30.png)', '12:30.png'],
  // 两头的空白去掉，和相对地址一样
  ['[甲](iCloud://笔记/甲.md\u3000)', 'iCloud://笔记/甲.md'],
  ['[甲](< iCloud://@收件箱/甲.md >)', 'iCloud://@收件箱/甲.md'],
  ['<a href=" Settings:// ">设置</a>', 'Settings://'],
  ['<map name="m"><area href="Local://甲.md"></map>', 'Local://甲.md'],
  ['![图](iCloud://笔记/图.png)', null],
  ['<video src="Local://a.mp4" poster="Settings://x"></video>', null],
  ['<svg><a xlink:href="Settings://附件"><text>x</text></a></svg>', null],
  ['[别的 App](obsidian://open)', null],
  ['[少了斜杠](iCloud:/笔记/甲.md)', 'iCloud:/笔记/甲.md'],
  ['[没有斜杠](iCloud:笔记/甲.md)', 'iCloud:笔记/甲.md'],
  ['![图](iCloud:笔记/图.png)', null],
  ['<a href="i Cloud://笔记/甲.md">有空格</a>', null],
  ['[像的](iCloudx://笔记/甲.md)', null],
  ['<iCloud:/笔记/甲.md>', 'iCloud:/笔记/甲.md'],
  ['[两个冒号](settings::Config)', null],
  ['<a href="javascript:Settings://">混进来的</a>', null],
];
const keptAddresses = await page.evaluate((sources) => sources.map((source) => {
  const box = document.createElement('template');
  box.innerHTML = window.MDPreview.toHtml(source);
  const el = box.content.querySelector('a, area, img, video');
  return ['href', 'xlink:href', 'src', 'poster'].map((name) => el.getAttribute(name)).find((value) => value !== null) ?? null;
}), addresses.map(([source]) => source));
assert.deepEqual(keptAddresses.map((href) => href && decodeURIComponent(href)), addresses.map(([, href]) => href), '斟酌自己的地址只在链接里放行');
phase = '常规';

// ---- 4. 长文耗时 ----
const long = fs.readFileSync(path.join(samples, 'long-100k.md'), 'utf8');
const runs = [];
for (let i = 0; i < 3; i++) runs.push((await page.evaluate((t) => window.MDPreview.render(t), long)).htmlMs);
report.longDoc = { 字符数: long.length, 三次渲染毫秒: runs };

// ---- 5. 深色与纯黑 ----
// 页面自己不铺底色，露出网页视图的底色：iPad 窗口化时系统把深色底抬成深灰，写死的黑色就对不上编辑区了
const backgrounds = () => page.evaluate(() => [document.documentElement, document.body, document.querySelector('.markdown-body')]
  .map((element) => getComputedStyle(element).backgroundColor));
report.themes = {};
for (const colorScheme of ['light', 'dark']) {
  await page.emulateMedia({ colorScheme });
  await page.evaluate((mdText) => window.MDPreview.render(mdText), sample);
  for (const oled of [false, true]) {
    await page.evaluate((on) => window.MDPreview.setOLED(on), oled);
    report.themes[`${colorScheme}${oled ? '，纯黑背景' : ''}`] = await backgrounds();
  }
}
for (const [theme, colors] of Object.entries(report.themes)) assert.deepEqual(colors, Array(3).fill('rgba(0, 0, 0, 0)'), theme);

// ---- 6. 不带 ELK 回退 ----
const elkCases = [
  ['---', 'config:', '  layout: elk', '---', 'flowchart LR', '  A --> B --> C'],
  ['%%{init: {"layout": "elk.stress"}}%%', 'flowchart TD', '  C --> D'],
  ['flowchart-elk TD', '  E --> F'],
];
const elkMd = elkCases.map((l) => ['```mermaid', ...l, '```', ''].join('\n')).join('\n');
await page.evaluate((t) => window.MDPreview.render(t), elkMd);
const elk = await page.evaluate(() => ({
  出图: document.querySelectorAll('#content .mermaid-block.mermaid-done svg').length,
  报错: Array.from(document.querySelectorAll('#content .mermaid-error')).map((e) => e.textContent.slice(0, 120)),
}));
report.elk回退 = elk;
assert.deepEqual(elk, { 出图: elkCases.length, 报错: [] });

// ---- 7. v0.3.2-35 审计回归（循环 YAML、标题锚点） ----
const auditMd = [
  '---',
  'a: &loop',
  '  b: *loop',
  '---',
  '',
  '# 第一节',
  '',
  '## 同名标题',
  '',
  '## 同名标题',
].join('\n');
phase = '过滤测试';
await page.evaluate((t) => window.MDPreview.render(t), auditMd);
const auditDom = await page.evaluate(() => ({
  frontmatterCells: document.querySelectorAll('#content table.frontmatter td').length,
  headingIds: Array.from(document.querySelectorAll('#content h1, #content h2')).map((el) => el.id),
}));
phase = '常规';
report.auditRegression = auditDom;
assert.ok(auditDom.frontmatterCells >= 1, '循环 YAML 别名不应栈溢出崩溃');
assert.deepEqual(auditDom.headingIds, ['user-content-第一节', 'user-content-同名标题', 'user-content-同名标题-1'], '标题应生成唯一锚点 ID');

// ---- 8. 标题锚点：同名去重、user-content- 前缀、链接解析（规则同 GitHub 用的 github-slugger） ----
// 前缀是为了不和外壳的 <article id="content"> 撞名，也不被 DOMPurify 当成 DOM Clobbering 删掉（links、images、name 等）。
await page.emulateMedia({ colorScheme: 'light' });
await page.evaluate(() => window.MDPreview.setOLED(false));
const anchorHeadings = [
  ['a', 'a'],
  ['a-1', 'a-1'],
  ['a', 'a-2'], // 第二个 a 顺延到 -1 会和上一个标题撞号，要接着往后数
  ['content', 'content'],
  ['Links', 'links'],
  ['Images', 'images'],
  ['Name', 'name'],
  ['中文', '中文'],
  ['中文', '中文-1'],
  ['Q & A', 'q--a'], // 空格逐个换成连字符，不合并
  ['第一章 · 总论', '第一章--总论'],
  ['全角　空格', '全角空格'], // 只有 ASCII 空格变连字符，全角空格去掉
  ['Café', 'café'], // 组合附加符号保留
  ['🚀 Features', '-features'], // 表情去掉，空格留下
  ['<span></span> 前导', '-前导'], // 不去首尾空格（同 GitHub）
  ['质能 $E=mc^2$', '质能-emc2'], // 公式按源码算
];
const anchorMd = [
  ...anchorHeadings.flatMap(([text]) => [`# ${text}`, '']),
  '正文引用脚注[^1]，[跳到第三个 a](#a-2)，[回到顶部](#top)。',
  '',
  '<a name="raw-anchor"></a>',
  '',
  '<div id="raw-id">原始 HTML 的 id</div>',
  '',
  '[^1]: 脚注内容。',
  '',
].join('\n');
await page.evaluate((t) => window.MDPreview.render(t), anchorMd);
const anchorQueries = [
  'a', 'a-1', 'a-2', 'content', 'links', 'Links', 'images', 'name',
  '中文', '中文-1', '%E4%B8%AD%E6%96%87-1', 'q--a', '第一章--总论', '全角空格', 'café', '-features', '-前导', '质能-emc2',
  'fn1', 'fnref1', 'raw-anchor', 'raw-id', 'user-content-a', 'nonexistent', '',
];
const anchorDom = await page.evaluate((queries) => {
  const headings = Array.from(document.querySelectorAll('#content h1'));
  const allIds = Array.from(document.querySelectorAll('[id]')).map((el) => el.id);
  const describe = (el) => {
    if (!el) return null;
    const h = headings.indexOf(el);
    if (h >= 0) return `h1[${h}]`;
    return `${el.tagName.toLowerCase()}#${el.id || el.getAttribute('name')}`;
  };
  return {
    headingIds: headings.map((h) => h.id),
    duplicateIds: allIds.filter((id, i) => allIds.indexOf(id) !== i),
    contentElement: document.getElementById('content').tagName,
    resolved: Object.fromEntries(queries.map((q) => [q, describe(window.MDPreview.anchorTarget(q))])),
  };
}, anchorQueries);
report.anchors = anchorDom;
assert.deepEqual(anchorDom.headingIds, anchorHeadings.map(([, slug]) => `user-content-${slug}`), '标题 ID 应同 GitHub：去重不撞号、带 user-content- 前缀');
assert.deepEqual(anchorDom.duplicateIds, [], '整页不应有重复的 id');
assert.equal(anchorDom.contentElement, 'ARTICLE', '#content 仍是外壳的 <article>');
assert.deepEqual(anchorDom.resolved, {
  'a': 'h1[0]',
  'a-1': 'h1[1]',
  'a-2': 'h1[2]',
  'content': 'h1[3]',
  'links': 'h1[4]',
  'Links': 'h1[4]', // 大小写不同也找得到标题
  'images': 'h1[5]',
  'name': 'h1[6]',
  '中文': 'h1[7]',
  '中文-1': 'h1[8]',
  '%E4%B8%AD%E6%96%87-1': 'h1[8]',
  'q--a': 'h1[9]',
  '第一章--总论': 'h1[10]',
  '全角空格': 'h1[11]',
  'café': 'h1[12]',
  '-features': 'h1[13]',
  '-前导': 'h1[14]',
  '质能-emc2': 'h1[15]',
  'fn1': 'li#fn1',
  'fnref1': 'a#fnref1',
  'raw-anchor': 'a#raw-anchor',
  'raw-id': 'div#raw-id',
  'user-content-a': 'h1[0]',
  'nonexistent': null,
  '': null,
}, '锚点解析：先找带前缀的标题，再在正文里找 id、name');

// 滚动：标题贴到锚点避让处；点页内链接（含脚注、#top）只滚动，不导航
await page.evaluate(() => window.MDPreview.setContentInsets(40, 0, 40));
const anchorScroll = await page.evaluate(() => {
  window.scrollTo(0, 0);
  const headings = document.querySelectorAll('#content h1');
  const found = window.MDPreview.scrollToAnchor('a-2', { behavior: 'auto' });
  const top = headings[2].getBoundingClientRect().top;
  const missing = window.MDPreview.scrollToAnchor('nonexistent', { behavior: 'auto' });
  return { found, top, missing, scrollYAfterMissing: window.scrollY };
});
assert.equal(anchorScroll.found, true);
assert.ok(Math.abs(anchorScroll.top - 40) < 1.5, `scrollToAnchor 应让标题贴到避让处（实际 ${anchorScroll.top}）`);
assert.equal(anchorScroll.missing, false, '找不到的锚点不滚动');
assert.ok(anchorScroll.scrollYAfterMissing > 0, '找不到的锚点不应把页面滚回顶部');
const urlBeforeAnchorClick = page.url();
await page.evaluate(() => window.scrollTo(0, 0));
await page.click('#content a[href="#a-2"]');
await page.waitForFunction(() => Math.abs(document.querySelectorAll('#content h1')[2].getBoundingClientRect().top - 40) < 1.5, null, { timeout: 3000 });
await page.click('#content sup a[href="#fn1"]');
await page.waitForFunction(() => {
  const r = document.getElementById('fn1').getBoundingClientRect();
  return r.top >= 0 && r.bottom <= window.innerHeight && window.scrollY > 0;
}, null, { timeout: 3000 });
await page.click('#content a[href="#top"]');
await page.waitForFunction(() => window.scrollY === 0, null, { timeout: 3000 });
assert.equal(page.url(), urlBeforeAnchorClick, '点页内锚点不得导航');

// 顶部留白变了（横幅出来、收起）：停在最顶的跟着让位，读到中间的画面不动
const insetShift = await page.evaluate(() => {
  const heading = document.querySelectorAll('#content h1')[2];
  const top = () => heading.getBoundingClientRect().top;
  const change = (inset) => { const before = top(); window.MDPreview.setContentInsets(inset, 0, inset); return Math.round(top() - before); };
  window.scrollTo(0, 0);
  const atTop = [change(170), change(40)];
  window.scrollTo(0, 300);
  const reading = [change(170), change(40)];
  return { atTop, reading, scrollY: window.scrollY };
});
assert.deepEqual(insetShift, { atTop: [130, -130], reading: [0, 0], scrollY: 300 });

// 文首在避让处上面另外空着：第0行是最顶上，留白照样露出来；别的行停在避让处，不带这一截。停在最顶时读到的也是第0行
const spaceAboveText = await page.evaluate(() => {
  window.MDPreview.setContentInsets(52, 0, 40);
  const headings = document.querySelectorAll('#content h1');
  window.scrollTo(0, 300);
  window.MDPreview.scrollToLine(0);
  const first = { scrollY: window.scrollY, top: headings[0].getBoundingClientRect().top, line: window.MDPreview.topLine() };
  const line = Number(headings[2].dataset.line);
  window.MDPreview.scrollToLine(line);
  return { first, line, top: headings[2].getBoundingClientRect().top, readBack: window.MDPreview.topLine() };
});
assert.deepEqual(spaceAboveText.first, { scrollY: 0, top: 52, line: 0 });
// 从最顶往下滚是连续的：并排时编辑区滚一点，预览也只滚一点，不会一下跳过留白那一截；停在留白里，记下那一行也滚得回来。
// 开头是列表（外层和第一项是同一行）、前面有空行的也一样。指向正文开头的，回到最顶
const nearTop = await page.evaluate(async () => {
  const nextFrame = () => new Promise((r) => requestAnimationFrame(() => r()));
  const result = {};
  for (const [name, text] of [['标题', '# 甲\n\n正文\n\n正文\n'], ['列表', '- 甲\n- 乙\n\n正文\n'], ['前面有空行', '\n\n# 甲\n\n正文\n\n[回到顶部](#甲)\n']]) {
    await window.MDPreview.render(text + '\n正文\n'.repeat(60));
    const start = Number(document.querySelector('#content [data-line]').dataset.line);
    const lines = [];
    const wrong = [];
    for (let y = 0; y <= 30; y += 1) {
      window.scrollTo(0, y);
      await nextFrame();
      const line = window.MDPreview.topLine();
      lines.push(line);
      window.MDPreview.scrollToLine(line);
      if (window.scrollY !== y) wrong.push(`${y}→${window.scrollY}`);
    }
    window.MDPreview.scrollToLine(start + 0.01);
    const justBelow = window.scrollY;
    window.scrollTo(0, 200);
    window.MDPreview.scrollToLine(start);
    const jump = window.scrollY;
    window.scrollTo(0, 200);
    const found = window.MDPreview.scrollToAnchor('甲', { behavior: 'auto' });
    result[name] = { first: lines[0] - start, rises: lines.every((line, i) => i === 0 || line > lines[i - 1]), wrong, justBelow, jump, anchor: found ? window.scrollY : null };
  }
  return result;
});
for (const [name, at] of Object.entries(nearTop)) {
  assert.deepEqual({ first: at.first, rises: at.rises, wrong: at.wrong, jump: at.jump }, { first: 0, rises: true, wrong: [], jump: 0 }, `${name}：${JSON.stringify(at)}`);
  assert.ok(at.justBelow <= 1, `${name}：滚一点就跳了${at.justBelow}`);
  assert.equal(at.anchor, name === '列表' ? null : 0, `${name}：页内链接指向开头`);
}
assert.ok(Math.abs(spaceAboveText.top - 40) < 1.5, `第${spaceAboveText.line}行应停在避让处（实际${spaceAboveText.top}）`);
assert.ok(Math.abs(spaceAboveText.readBack - spaceAboveText.line) < 0.1, `读回来应是第${spaceAboveText.line}行（实际${spaceAboveText.readBack}）`);
await page.evaluate(() => window.MDPreview.setContentInsets(0, 0, 0));

// ---- 9. Mermaid 画到一半切换深浅色：收尾等最新一轮画完，缓存不串色，屏外公式照常按需渲染 ----
// 切换前排着队的图如果按新主题画、却存进旧主题的缓存键，切回来就会拿到颜色不对的图。
const svgThemes = () => Array.from(document.querySelectorAll('#content .mermaid-block')).map((block) => {
  const svg = block.querySelector('svg');
  if (!svg) return 'pending';
  const style = Array.from(svg.querySelectorAll('style')).map((s) => s.textContent).join('\n');
  if (/#ececff/i.test(style)) return 'light'; // default 主题的节点底色
  if (/#1f2020/i.test(style)) return 'dark'; // dark 主题的节点底色
  return 'unknown';
});
const themeTag = `t${Date.now().toString(36)}`; // 避开前面各节留下的缓存
const diagramCount = 8; // 小图，全部落在视口附近，都在 render() 里排队画（不走屏外按需渲染）
const formulaCount = 30; // 超过 24 个走 IntersectionObserver 按需渲染
const themeMd = [
  ...Array.from({ length: diagramCount }, (_, i) => [
    '```mermaid', 'flowchart LR', `  ${themeTag}n${i}a[起点${i}] --> ${themeTag}n${i}b[终点${i}]`, '```', '',
  ]).flat(),
  ...Array.from({ length: 80 }, (_, i) => [`填充段落${i}，把下面的公式推到视口和预渲染范围以外。`, '']).flat(),
  ...Array.from({ length: formulaCount }, (_, i) => [`公式 $y_{${i}} = ${themeTag.length}x^{${i}}$`, '']).flat(),
].join('\n');
await page.emulateMedia({ colorScheme: 'light' });
await page.evaluate(() => window.MDPreview.render('```mermaid\nflowchart LR\n  x --> y\n```\n')); // 确保 Mermaid 已加载
// 每张图的渲染前加 150ms 延迟，保证切换深浅色时后面的图还在排队（不依赖机器快慢）
await page.evaluate(() => {
  const m = window.mermaid;
  window.__mermaidRender = m.render;
  m.render = async (...args) => {
    await new Promise((r) => setTimeout(r, 150));
    return window.__mermaidRender.apply(m, args);
  };
});
await page.evaluate(() => window.scrollTo(0, 0));
await page.evaluate((t) => { window.__themeRender = window.MDPreview.render(t); }, themeMd);
await page.waitForFunction(() => document.querySelector('#content .mermaid-block.mermaid-done'), null, { polling: 'raf', timeout: 20000 });
const doneAtSwitch = await page.evaluate(() => document.querySelectorAll('#content .mermaid-block.mermaid-done').length);
await page.emulateMedia({ colorScheme: 'dark' });
const themeStats = await page.evaluate(() => window.__themeRender);
const themesAfterSwitch = await page.evaluate(svgThemes);
await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
const formulasRendered = await page.waitForFunction((n) => document.querySelectorAll('#content .math-inline.math-done mjx-container').length === n, formulaCount, { timeout: 15000 })
  .then(() => true, () => false);
await page.evaluate(() => window.scrollTo(0, 0));
await page.emulateMedia({ colorScheme: 'light' });
const themeStatsBack = await page.evaluate((t) => window.MDPreview.render(t), themeMd);
const themesBack = await page.evaluate(svgThemes);
await page.evaluate(() => {
  window.mermaid.render = window.__mermaidRender;
  delete window.__mermaidRender;
});
report.mermaidTheme = {
  切换时已画好: doneAtSwitch,
  图数: diagramCount,
  切深色后: themesAfterSwitch.join(' '),
  上报的图数: themeStats && themeStats.diagrams,
  屏外公式按需渲染: formulasRendered,
  切回浅色后: themesBack.join(' '),
};
assert.ok(doneAtSwitch < diagramCount, '切换时应当还有图在排队（否则没测到画到一半切换）');
assert.ok(themeStats, '画到一半切换深浅色，render() 仍要上报 rendered');
assert.equal(themeStats.diagrams, diagramCount);
assert.deepEqual(themesAfterSwitch, Array(diagramCount).fill('dark'), 'render() 收尾时所有图都应是深色');
assert.equal(formulasRendered, true, '切换深浅色不应打断公式的按需渲染');
assert.equal(themeStatsBack.diagrams, diagramCount);
assert.deepEqual(themesBack, Array(diagramCount).fill('light'), '切回浅色后不应拿到串色的缓存');

// ---- 10. 链接分析（links.js）和预览渲染出来的逐一比 ----
// App 的断链检查、反向链接靠它。App 里跑在 JSContext，没有网页对象，这里也放进空的环境里跑。
// 预览里点得动的才算链接，一个不能多、一个不能少；标题的锚点也一样。脚注自己生成的链接不算。
const linksWorld = vm.createContext({});
vm.runInContext(fs.readFileSync(path.join(dist, 'links.js'), 'utf8'), linksWorld);
const analyzeLinks = (text) => JSON.parse(linksWorld.MDLinks.analyze(text));
const linkCases = String.raw`---
tags: [甲, 乙]
---
# 🚀 开始
## Q & A
## Q & A
### ![图标](a.png) ${'`'}代码${'`'}、$x^2$

[一](a%20b.md)[二](<a b.md>)[转义](a\(1\).md)[实体](a&amp;b.md)[空的]()[查询](a.md?raw=1#节)[锚点](#开始)
[跨行
文字](b.md "标题")，[地址换行](
c.md)，[引用][Ref]，[ref]，[没有定义][nope]，write[s]，README.md，https://example.com/a.md

> 引用里[换
> 行](d.md)

> [!NOTE]
> 提示块[三](e.md)

| 表 | 头 |
| --- | --- |
| [a\|b](f.md) | [同样](g.md) [同样](g.md) |

- [ ] 任务[四](h.md)
  [![图](i.png)](j.md)

<p><a href="k.md?a=1&amp;b=2"><img src='l.png'></a><!-- <img src="no.png"> --><video src="m.mp4" poster="n.png"></video></p>

行内<a href=o.md>五</a>和<!-- [注释](no.md) --><img src="p.png" alt="[x](no.md)">，行内脚注^[里面[六](q.md)]，脚注[^1]

脚注套脚注^[外面^[头一个不显示[九](no.md)]和^[第二个[十](u.md)]]，图片说明里的![图^[说明[十一](v.md)]](w.png)

${'`'}[代码](no.md)${'`'}，$f[x](no.md)$，\([y](no.md)\)，\[不是](r.md)，[脚本](javascript:alert(1))

$$
\left[ a \right](no.md)
$$

    [缩进代码](no.md)

[ref]: s.md
[没用到]: no.md

[^1]: 脚注里[七](t.md)
[^2]: 没引用的脚注[八](no.md)
`;
// 不规范的、看不见的 HTML：浏览器怎么认，这里就得怎么认
const htmlCases = String.raw`<p align="center"><img src="a.png"width="200"><img src="b.png" src="no.png"><img alt="他说"好"的图" src="c.png">
<a href=d.md?x=1>甲</a><img/src="e.png"/width=2><a @click="x" 名="y" HREF="f.md">乙</a><a href>空的</a></p>

<div><!-- <a href="no.md">x</a> --!><a href="g.md">丙</a><!--><a href="h.md">丁</a><?php echo "<a href=no.md>" ?><!X y><a href="i.md">戊</a></div>

<table>
<tr><td><a href="j.md">己</a></td></tr>
<!--
<tr><td><a href="no.md">x</a></td></tr>

<tr><td><a href="no.md">x</a></td></tr>

[藏着](no.md)![藏着](no.png)

# 藏着的标题

-->

<p>-->
</table>

## 露出来的标题

${['script', 'style', 'textarea', 'title', 'noscript', 'iframe', 'xmp', 'template', 'noembed', 'noframes'].map((tag) => `<${tag}>
s = '<img src="' + base + '/no.png">';

t = "<a href='no.md'>x</a>"; [x](no.md)

</${tag}>

字<${tag}><a href="no.md">x</a></${tag}>[${tag}后面](${tag}.md)
`).join('\n')}
<constructor name="x" length="3"><a href="k.md">庚</a></constructor>

> [!NOTE] 见<a href="l.md">辛</a>和[不是](no.md)
> [壬](m.md)

<div>
<!没有收尾

[癸](n.md)
`;
// 斟酌自己的地址，写在链接里的才点得动
const addressCases = `[甲](iCloud://笔记/甲.md) <Local://散.md> [小写](settings://附件) ![图](iCloud://笔记/图.png) <a href='External://资料/'>乙</a>\n`;
const linkTexts = [['各种写法', linkCases], ['怪HTML', htmlCases], ['斟酌的地址', addressCases], ...fs.readdirSync(samples).filter((name) => name.endsWith('.md')).sort()
  .map((name) => [name, fs.readFileSync(path.join(samples, name), 'utf8')])];
report.linkAnalysis = {};
for (const [name, text] of linkTexts) {
  const rendered = await page.evaluate((t) => {
    const box = document.createElement('template');
    box.innerHTML = window.MDPreview.toHtml(t);
    const links = [];
    for (const [selector, attribute] of [['a[href], area[href]', 'href'], ['img, video, audio, source, track', 'src'], ['video', 'poster']]) {
      for (const el of box.content.querySelectorAll(selector)) {
        if (el.hasAttribute(attribute) && !el.matches('.footnote-ref a, .footnote-backref')) links.push(el.getAttribute(attribute));
      }
    }
    const headings = Array.from(box.content.querySelectorAll('h1, h2, h3, h4, h5, h6'));
    return { links, headings: headings.map((el) => el.id), headingLines: headings.map((el) => Number(el.dataset.line)) };
  }, text);
  const analyzed = analyzeLinks(text);
  const isAddress = (href) => /^(local|icloud|external|settings):/i.test(href);
  const isLocal = (href) => !/^([a-z][a-z0-9+.-]*:|\/\/)/i.test(href) || isAddress(href);
  const local = (hrefs) => hrefs.filter(isLocal).sort();
  // 图片里写斟酌的地址，预览去掉，断链检查当成够不着（`LinkDestination`）
  const shown = analyzed.links.filter((link) => link.kind === 'link' || !isAddress(link.href));
  assert.deepEqual(local(shown.map((link) => link.href)), local(rendered.links), `${name}：链接应和预览一致`);
  const headings = analyzed.anchors.filter((anchor) => anchor.kind === 'heading').map((anchor) => `user-content-${anchor.id}`);
  assert.deepEqual(headings, rendered.headings, `${name}：标题锚点应和预览一致`);
  assert.deepEqual(analyzed.headings.map((heading) => heading.line), rendered.headingLines, `${name}：标题在哪一行应和预览一致`);
  for (const link of analyzed.links) assert.ok(link.length > 0, `${name}：没有找到 ${link.href} 在哪儿`);
  report.linkAnalysis[name] = { 链接: local(rendered.links).length, 标题: headings.length };
}
assert.equal(report.linkAnalysis.各种写法.链接, 31, '两边都少认了也要看得出来');
assert.equal(report.linkAnalysis.斟酌的地址.链接, 4);
assert.equal(report.linkAnalysis.怪HTML.链接, 25, '两边都少认了也要看得出来');
assert.ok(report.linkAnalysis['long-100k.md'].标题 > 50);
assert.ok(analyzeLinks('<div><noscript>没有收尾</div>\n\n[后面](a.md)\n').links.some((link) => link.href === 'a.md'), '没有收尾的<noscript>只藏到外层标签为止，后面的不能丢');

// 从大纲里删掉一节以前核对的标题：没有字的也算，套在列表、引用里的标出来，代码、注释里的不算
assert.deepEqual(
  analyzeLinks('# 甲\n1. ```sh\n   # 代码\n   ```\n\n#\n\n$$100\n\n> # 引用里\n\n- 项\n\n  ## 列表里\n\n<!--\n# 注释里\n-->\n\n乙\n===\n').headings,
  [[0, false], [5, false], [9, true], [13, true], [19, false]].map(([line, isNested]) => ({ line, isNested })),
);

// 每个链接写在哪儿：⟦⟧ 圈出真正的链接，去掉以后才是正文。一样的字在代码、图片、别的链接里也有，不能指到那里去
const marked = String.raw`| 写法 | 效果 |
| --- | --- |
| ${'`'}[文字](a.md)${'`'} | ⟦[文字](a.md)⟧ |
| ⟦[甲\|乙](a.md)⟧ | ${'`'}[甲\|乙](a.md)${'`'}⟦[甲\|乙](a.md)⟧ |

${'`'}[文字](a.md)${'`'}\[文字](a.md)$[文字](a.md)$
⟦[文字](a.md)⟧和⟦[文字](a.md)⟧

⟦![图](a.png)⟧，原图见⟦[图](a.png)⟧，⟦[⟦![图](a.png)⟧](a.png)⟧

见⟦[手册][m]⟧，下文简称⟦[m]⟧。⟦[手册
  手册](a.md)⟧和⟦[手册
手册](a.md)⟧

> 第一行⟦[手册
> 　手册](a.md)⟧
> - [ ] ${'`'}[手册](a.md)${'`'}⟦[手册](a.md)⟧

第一章⟦[书](a.md)⟧，^[脚注⟦[书](a.md)⟧]

第二章^[参考⟦[书](a.md)⟧第3页，⟦<a href="a.md">⟧书</a>]⟦[书](a.md)⟧^[又见⟦[书](a.md)⟧]，⟦<a href="a.md">⟧书</a>

套着的^[外^[不显示[书](a.md)]^[显示⟦[书](a.md)⟧]]⟦![书^[⟦[书](a.md)⟧]](a.png)⟧⟦[书](a.md)⟧

> [!NOTE] 标题里⟦<a href="a.md">⟧书</a>和[书](a.md)
> 正文⟦<a href="a.md">⟧书</a>⟦[书](a.md)⟧
>
> 第二段⟦[书](a.md)⟧

<!-- <a href="a.md"> --><!-- 注释 -->⟦<a href="a.md">⟧书</a>

[m]: a.md
`;
const expected = [];
const opened = [];
let unmarked = '';
for (const char of marked) {
  if (char === '⟦') opened.push(unmarked.length);
  else if (char === '⟧') { const start = opened.pop(); expected.push([start, unmarked.slice(start), unmarked.slice(0, start).split('\n').length - 1]); } else unmarked += char;
}
assert.deepEqual(
  analyzeLinks(unmarked).links.map(({ start, length, line }) => [start, unmarked.slice(start, start + length), line]),
  expected.sort((a, b) => a[0] - b[0]), '每个链接都应指到自己写的地方',
);

// 哪些锚点跳得到：同一张表，这里问预览，包测试 LinkAnalyzerTests 问断链检查用的 reaches
for (const { markdown, reaches, misses } of JSON.parse(fs.readFileSync(new URL('anchors.json', import.meta.url), 'utf8'))) {
  const jumps = await page.evaluate(async ({ text, ids }) => {
    await window.MDPreview.render(text);
    return ids.filter((id) => window.MDPreview.scrollToAnchor(id, { behavior: 'instant' }));
  }, { text: markdown, ids: [...reaches, ...misses] });
  assert.deepEqual(jumps, reaches, `${JSON.stringify(markdown)}：跳得到的应和表里一致`);
}

// ---- 10b. 待办的方框 ----
// 哪一行有方框、勾没勾：同一张表，这里问预览，包测试 TaskListTests 拿它核对改的是源码里哪个字
for (const marked of JSON.parse(fs.readFileSync(new URL('tasks.json', import.meta.url), 'utf8'))) {
  const markdown = marked.replace(/[⟦⟧]/g, '');
  const expected = marked.split(/\r\n|\r|\n/).flatMap((text, line) => [...text.matchAll(/⟦(.)⟧/g)].map(([, mark]) => [line, mark !== ' ']));
  const shown = await page.evaluate(async (text) => {
    await window.MDPreview.render(text);
    return [...document.querySelectorAll('#content input')].map((box) => [Number(box.dataset.task), box.checked]).sort((a, b) => a[0] - b[0]);
  }, markdown);
  assert.deepEqual(shown, expected, `${JSON.stringify(markdown)}：方框在哪几行`);
}

const tasks = '正文\n\n- [ ] 甲\n- [x] 乙 `a`[丙](b.md)\n  - [ ] 丁\n\n<input type="checkbox" class="task-list-item-checkbox">\n';
const boxes = () => page.evaluate(() => [...document.querySelectorAll('#content input')].map((box) => [box.disabled, box.checked]));
await page.evaluate((text) => window.MDPreview.render(text, { serial: 7 }), tasks);
assert.equal(await page.evaluate(() => document.documentElement.dataset.renderSerial), '7', 'App 靠它认出点的是哪一遍画的');
assert.deepEqual(await boxes(), [[true, false], [true, true], [true, false], [true, false]], '没说能点以前都不能点');
await page.evaluate(() => window.MDPreview.setTasksEnabled(true));
assert.deepEqual(await boxes(), [[false, false], [false, true], [false, false], [true, false]], '用标签写的方框对不上源码，不能点');
await page.evaluate(() => window.MDPreview.setTask(2, true));
await page.evaluate(() => window.MDPreview.setTask(3, false));
assert.deepEqual((await boxes()).map(([, checked]) => checked), [true, false, false, false]);
await page.evaluate((text) => window.MDPreview.render(text), tasks);
assert.deepEqual((await boxes()).map(([disabled]) => disabled), [false, false, false, true], '重画以后还能点');
assert.deepEqual(await page.evaluate(() => [...document.querySelectorAll('#content input[data-task]')].map((box) => box.getAttribute('aria-label'))), ['甲', '乙 a丙', '丁']);
const odd = ["用 `grep 'foo$'` 找", '花 $& 元', '$$ 和 $` 和 $1', '<b>"粗"</b>'];
const oddNames = await page.evaluate(async (lines) => {
  await window.MDPreview.render(lines.map((line) => `- [ ] ${line}`).join('\n'));
  return [...document.querySelectorAll('#content li')].map((item) => [item.querySelector('input[data-task]')?.getAttribute('aria-label'), item.textContent.trim()]);
}, odd);
assert.deepEqual(oddNames, ["用 grep 'foo$' 找", '花 $& 元', '$$ 和 $` 和 $1', '"粗"'].map((text) => [text, text]), '待办的字里有替换用的符号、引号、标签');
await page.evaluate((text) => window.MDPreview.render(text), tasks);
assert.equal(await page.evaluate((text) => window.MDPreview.toRichTextHtml(text).match(/<label|task-box|data-task|aria-label/), tasks), null, '拷贝成富文本时不带');

// 包着的那一层不改排版；点按区比方框大，不和别的方框叠在一起，也不盖住后面的字：头一个字就是链接的，点它的左边沿还是打开链接。
// 从右往左写的一样。在方框四周偏一点的地方点，收到的是它。自己写的 <label> 不受影响
const layout = () => page.evaluate(() => [...document.querySelectorAll('#content li')].map((item) => {
  const range = document.createRange();
  const text = document.createTreeWalker(item, NodeFilter.SHOW_TEXT, (node) => (node.data.trim() ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP)).nextNode();
  range.selectNodeContents(text);
  const [box, words] = [item.querySelector('input').getBoundingClientRect(), range.getBoundingClientRect()];
  return [item.getBoundingClientRect().height, box.x, box.y, words.x, words.y].map((n) => Math.round(n * 10) / 10);
}));
for (const size of [13, 17, 25]) {
  await page.evaluate((px) => window.MDPreview.setFontSize(px), size);
  const wrapped = await layout();
  const missed = await page.evaluate(() => [...document.querySelectorAll('#content input[data-task]')].flatMap((box) => {
    const r = box.getBoundingClientRect();
    const spots = { 正中: [r.x + r.width / 2, r.y + r.height / 2], 上: [r.x + r.width / 2, r.y - 4], 下: [r.x + r.width / 2, r.bottom + 4], 左: [r.x - 9, r.y + r.height / 2] };
    return Object.entries(spots).filter(([, [x, y]]) => document.elementFromPoint(x, y)?.closest('label')?.control !== box).map(([name]) => `${box.dataset.task}${name}`);
  }));
  assert.deepEqual(missed, [], `字号${size}：这几处点不中方框`);
  // 拆掉那一层，就是原来的样子
  await page.evaluate(() => { for (const label of document.querySelectorAll('#content .task-box')) label.replaceWith(...label.childNodes); });
  assert.deepEqual(wrapped, await layout(), `字号${size}：包了一层以后排版变了`);
  await page.evaluate((text) => window.MDPreview.render(text), tasks);
}
for (const [size, dir] of [[13, 'ltr'], [17, 'ltr'], [25, 'ltr'], [17, 'rtl']]) {
  const place = await page.evaluate(async ([px, direction]) => {
    window.MDPreview.setFontSize(px);
    await window.MDPreview.render(`<div dir="${direction}">\n\n- [ ] [甲乙丙](a.md)\n- [ ] <label>丁戊</label>\n\n</div>\n`);
    const [link, own] = [document.querySelector('#content a'), [...document.querySelectorAll('#content label')].at(-1)];
    const [first, second] = [...document.querySelectorAll('#content input[data-task]')].map((box) => box.getBoundingClientRect());
    const [a, b] = [link.getBoundingClientRect(), own.getBoundingClientRect()];
    const start = direction === 'ltr' ? a.left + 1 : a.right - 1;
    return {
      edge: document.elementFromPoint(start, a.y + a.height / 2) === link,
      gaps: direction === 'ltr' ? [a.left - first.right, b.left - second.right] : [first.left - a.right, second.left - b.right],
    };
  }, [size, dir]);
  assert.ok(place.edge, `字号${size}，${dir}：头一个字被方框的点按区盖住了`);
  for (const gap of place.gaps) assert.ok(gap > 0 && gap < size, `字号${size}，${dir}：方框和字隔${gap}`);
}
await page.evaluate(() => { window.MDPreview.setFontSize(16); window.MDPreview.setTasksEnabled(false); });

// ---- 11. 强调和 GitHub 一致：源码在 emphasis.test.mjs 里核对过，这里核对打包出来的 preview.js、links.js ----
const { styled } = await import('../../../scripts/gen-github-fixtures.mjs');
const styledCases = Object.values(JSON.parse(fs.readFileSync(
  new URL('../../../Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/styled-cases.json', import.meta.url), 'utf8'))).flat();
const styledHtml = await page.evaluate((texts) => texts.map((text) => window.MDPreview.toHtml(text)), styledCases.map(([input]) => input));
assert.deepEqual(styledHtml.map((html) => styled(html).trimEnd()), styledCases.map(([, github]) => github));
report.强调对照 = styledCases.length;
assert.equal(analyzeLinks('# ¥_甲_ 乙\n').anchors[0].id, '_甲_-乙', '¥不算标点，后面的_开不了，留在标题里');

// ---- 12. 代码块的拷贝按钮 ----
// 只给 Markdown 认出的代码块。拷的是什么：按钮旁边那段代码在页面上的字，末尾的换行不带（点按在 App 的桥接脚本里接，系统那头由 PreviewTabTests 测）
const codeBlocks = [
  '```js', 'const a = 1;', '```', '',
  '> ```', '> 引用里的 <b>&amp;', '> ```', '',
  '- 一项', '',
  '  ```sh', '  ls -a\tb', '', '  echo $PATH', '  ```', '',
  '隔开。', '',
  '    缩进代码', '',
  '```mermaid', 'graph TD; A-->B', '```', '',
  '```math', 'x^2', '```', '',
  '```', '```', '',
];
const lastBlock = ['```text', '最后一块', '```'];
// 照着标签写的不给按钮：它能藏字，看到的和拷到的会不一样
const handWritten = [
  '<div class="mdmde-code" data-md-code="0"><button class="mdmde-copy">拷</button><pre><code>手写 <span hidden>藏起来的</span></code></pre></div>', '',
  '<pre><code>另一个手写的</code></pre>', '',
];
await page.evaluate((text) => window.MDPreview.render(text), [...codeBlocks, ...handWritten, ...lastBlock].join('\n'));
assert.deepEqual(await page.evaluate(() => [...document.querySelectorAll('#content button')].map((button) => [
  button.className, button.getAttribute('aria-label'), button.parentElement.querySelector(':scope > pre > code').textContent.replace(/\n$/, ''),
])), ['const a = 1;', '引用里的 <b>&amp;', 'ls -a\tb\n\necho $PATH', '缩进代码', '最后一块'].map((text) => ['mdmde-copy', '拷贝代码', text]));
// YAML 头认不出来时也排成 <pre>，它不是代码块
await page.evaluate(() => window.MDPreview.render('---\n: : [\n---\n\n正文\n'));
assert.deepEqual(await page.evaluate(() => [document.querySelectorAll('#content pre.frontmatter').length, document.querySelectorAll('#content button').length]), [1, 0]);
assert.equal(await page.evaluate(() => window.MDPreview.toRichTextHtml('```js\na\n```\n\n    b\n').match(/mdmde|<button|<svg|data-md-code/)), null, '拷成富文本时不带');

// 套一层不改排版：拆掉它，正文开头末尾、引用里、列表里的各块位置和大小一样。20px 时一行高的代码块本来就高过按钮那道下限
await page.evaluate(() => window.MDPreview.setFontSize(20));
await page.evaluate((text) => window.MDPreview.render(text), [...codeBlocks, ...lastBlock].join('\n'));
const codeLayout = () => page.evaluate(() => [...document.querySelectorAll('#content > *, #content blockquote > *, #content li > *')].map((el) => {
  const r = el.getBoundingClientRect();
  return [r.x, r.y, r.width, r.height].map((n) => Math.round(n * 10) / 10);
}));
const boxed = await codeLayout();
await page.evaluate(() => {
  for (const box of document.querySelectorAll('#content .mdmde-code')) {
    box.querySelector(':scope > button')?.remove();
    box.replaceWith(...box.childNodes);
  }
});
assert.deepEqual(await codeLayout(), boxed, '套了一层以后排版变了');

// 按钮在代码块右上角，点偏一点也点得中；代码比这一块宽时，拖到底那一行的末尾露在按钮左边；短的不出横向滚动
const codeViewport = page.viewportSize();
await page.setViewportSize({ width: 390, height: 800 });
for (const size of [11, 16, 32]) {
  await page.evaluate((px) => window.MDPreview.setFontSize(px), size);
  await page.evaluate(() => window.MDPreview.render(`\`\`\`\n${'x'.repeat(300)}\n\`\`\`\n\n\`\`\`\n短\n\`\`\`\n`));
  const places = await page.evaluate(() => [...document.querySelectorAll('#content .mdmde-code')].map((box) => {
    const [pre, button] = [box.querySelector('pre'), box.querySelector('button')];
    const [outer, r] = [box.getBoundingClientRect(), button.getBoundingClientRect()];
    const scrolls = pre.scrollWidth > pre.clientWidth;
    pre.scrollLeft = 1e6;
    const text = document.createTreeWalker(pre, NodeFilter.SHOW_TEXT).nextNode();
    const last = document.createRange();
    last.setStart(text, text.data.trimEnd().length - 1);
    last.setEnd(text, text.data.trimEnd().length);
    return {
      scrolls,
      inside: r.top >= outer.top && r.bottom <= outer.bottom && Math.round(outer.right - r.right) === 8,
      size: [Math.round(r.width), Math.round(r.height)],
      clear: last.getBoundingClientRect().right <= r.left + 0.5,
      missed: [[r.left - 4, r.top + 16], [r.right + 4, r.top + 16], [r.left + 16, r.top - 4], [r.left + 16, r.bottom + 4]]
        .filter(([x, y]) => document.elementFromPoint(x, y)?.closest('button') !== button).length,
    };
  }));
  assert.deepEqual(places, [true, false].map((scrolls) => ({ scrolls, inside: true, size: [32, 32], clear: true, missed: 0 })), `字号${size}`);
}
// 换成勾：只露出勾那一个图标
const shownIcons = () => page.evaluate(() => [...document.querySelectorAll('#content button svg')].filter((svg) => svg.getClientRects().length).map((svg) => svg.getAttribute('class')));
assert.deepEqual(await shownIcons(), ['copy', 'copy']);
await page.evaluate(() => document.querySelector('#content button').classList.add('is-copied'));
assert.deepEqual(await shownIcons(), ['check', 'copy']);
await page.setViewportSize(codeViewport);
await page.evaluate(() => window.MDPreview.setFontSize(16));

report.过滤测试阶段的日志 = problems.filter((p) => p.phase === '过滤测试').map((p) => p.text.slice(0, 90));
report.控制台错误 = problems.filter((p) => p.phase === '常规').map((p) => p.text);
await browser.close();
server.close();
console.log(JSON.stringify(report, null, 2));
assert.equal(report.控制台错误.length, 0, '不应有脚本错误或内容安全策略违规');
console.log('全部通过');
