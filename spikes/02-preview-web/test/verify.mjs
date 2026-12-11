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

report.过滤测试阶段的日志 = problems.filter((p) => p.phase === '过滤测试').map((p) => p.text.slice(0, 90));
report.控制台错误 = problems.filter((p) => p.phase === '常规').map((p) => p.text);
await browser.close();
server.close();
console.log(JSON.stringify(report, null, 2));
assert.equal(report.控制台错误.length, 0, '不应有脚本错误或内容安全策略违规');
console.log('全部通过');
