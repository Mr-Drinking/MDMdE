// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 用无头 WebKit 实测预览页：功能覆盖、HTML/MathJax 安全过滤、内容安全策略、滚动同步精度、长文耗时。
// 用法：node test/verify.mjs      （先执行 node build.mjs）
// 需要 Playwright WebKit。结果打印到终端，截图存到系统临时目录（不写入仓库）。
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { webkit } = require('playwright');

const root = new URL('..', import.meta.url).pathname;
const dist = path.join(root, 'dist');
const shots = fs.mkdtempSync(path.join(os.tmpdir(), 'mdmde-preview-shots-'));

const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.md': 'text/markdown; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.woff2': 'font/woff2',
  '.png': 'image/png',
};
const server = http.createServer((req, res) => {
  const file = path.join(dist, decodeURIComponent(new URL(req.url, 'http://x').pathname));
  if (!file.startsWith(dist) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) { res.writeHead(404).end(); return; }
  res.writeHead(200, { 'content-type': TYPES[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const origin = `http://127.0.0.1:${server.address().port}`;

const browser = await webkit.launch();
const page = await browser.newPage({ viewport: { width: 900, height: 1100 } });
const problems = [];
let phase = '常规';
page.on('console', (m) => { if (m.type() === 'error') problems.push({ phase, text: m.text() }); });
page.on('pageerror', (e) => problems.push({ phase, text: String(e) }));

await page.goto(`${origin}/index.html`);
await page.waitForFunction(() => !!window.MDPreview);
await page.evaluate((base) => window.MDPreview.setBase(base), `${origin}/samples/`);

const sample = fs.readFileSync(path.join(dist, 'samples/gfm-kitchen-sink.md'), 'utf8');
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
  '公式安全：$\\href{javascript:alert(1)}{点}$ 与 $\\style{color:red}{x}$',
  '',
  '- [x] 合法任务复选框',
  '<kbd>保留</kbd>',
].join('\n');

phase = '过滤测试';
const hostileStats = await page.evaluate((t) => window.MDPreview.render(t), hostile);
await page.waitForTimeout(300);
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
report.safety = { ...safety, remoteMediaCount: hostileStats.remoteMediaCount };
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
assert.equal(hostileStats.remoteMediaCount, 1);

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
phase = '常规';

// ---- 4. 长文耗时 ----
const long = fs.readFileSync(path.join(dist, 'samples/long-100k.md'), 'utf8');
const runs = [];
for (let i = 0; i < 3; i++) runs.push((await page.evaluate((t) => window.MDPreview.render(t), long)).htmlMs);
report.longDoc = { 字符数: long.length, 三次渲染毫秒: runs };

// ---- 5. 深色与纯黑 ----
await page.emulateMedia({ colorScheme: 'dark' });
await page.evaluate((mdText) => window.MDPreview.render(mdText), sample);
const darkBg = await page.evaluate(() => getComputedStyle(document.body).backgroundColor);
await page.evaluate(() => window.MDPreview.setOLED(true));
const oledBg = await page.evaluate(() => getComputedStyle(document.querySelector('.markdown-body')).backgroundColor);
report.themes = { 深色背景: darkBg, 纯黑背景: oledBg };
assert.equal(darkBg, 'rgb(0, 0, 0)');
assert.equal(oledBg, 'rgb(0, 0, 0)');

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

// ---- 7. v0.3.2-35 审计回归（循环 YAML、标题锚点、picture srcset 远程检测） ----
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
  '',
  '<picture><source srcset="https://cdn.example/banner.avif 1x"></picture>',
].join('\n');
phase = '过滤测试';
const auditStats = await page.evaluate((t) => window.MDPreview.render(t), auditMd);
const auditDom = await page.evaluate(() => ({
  frontmatterCells: document.querySelectorAll('#content table.frontmatter td').length,
  headingIds: Array.from(document.querySelectorAll('#content h1, #content h2')).map((el) => el.id),
}));
phase = '常规';
report.auditRegression = { ...auditDom, remoteMediaCount: auditStats.remoteMediaCount };
assert.ok(auditDom.frontmatterCells >= 1, '循环 YAML 别名不应栈溢出崩溃');
assert.deepEqual(auditDom.headingIds, ['第一节', '同名标题', '同名标题-1'], '标题应生成唯一锚点 ID');
assert.equal(auditStats.remoteMediaCount, 1, '应计入 <picture><source srcset="https://...">');

report.过滤测试阶段的日志 = problems.filter((p) => p.phase === '过滤测试').map((p) => p.text.slice(0, 90));
report.控制台错误 = problems.filter((p) => p.phase === '常规').map((p) => p.text);
await browser.close();
server.close();
console.log(JSON.stringify(report, null, 2));
assert.equal(report.控制台错误.length, 0, '不应有脚本错误或内容安全策略违规');
console.log('全部通过');
