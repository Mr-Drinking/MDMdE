// 预览页的全部逻辑：Markdown → HTML（带源码行号）→ 过滤 → 数学公式 / Mermaid → 滚动同步。
// 原生端通过 window.MDPreview 调用；页面通过 webkit.messageHandlers.preview 回传消息。
import MarkdownIt from 'markdown-it';
import footnote from 'markdown-it-footnote';
import taskLists from 'markdown-it-task-lists';
import frontMatter from 'markdown-it-front-matter';
import alertsPlugin from 'markdown-it-github-alerts';
import katexPlugin from '@vscode/markdown-it-katex';
import katex from 'katex';
import hljs from 'highlight.js/lib/common';
import DOMPurify from 'dompurify';
import { parse as parseYaml } from 'yaml';

const pick = (m) => (m && m.default) || m;
const escapeHtml = (s) => String(s)
  .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

// ---------- 渲染管线 ----------

const md = new MarkdownIt({
  html: true,
  linkify: true,
  highlight(code, lang) {
    if (lang && hljs.getLanguage(lang)) {
      try { return hljs.highlight(code, { language: lang, ignoreIllegals: true }).value; } catch (e) { /* 退回纯文本 */ }
    }
    return '';
  },
});
md.use(footnote)
  .use(taskLists, { enabled: false, label: false })
  .use(frontMatter, () => {})
  .use(pick(alertsPlugin))
  .use(pick(katexPlugin), { throwOnError: false });

// 给每个块级元素标上源码起始行（从 0 数），滚动同步靠它。做法与 VS Code 的预览相同。
const SELF_CLOSING_WITH_LINE = new Set(['fence', 'code_block', 'hr']);
md.core.ruler.push('source_lines', (state) => {
  for (const token of state.tokens) {
    if (token.map && (token.nesting === 1 || SELF_CLOSING_WITH_LINE.has(token.type))) {
      token.attrSet('data-line', String(token.map[0]));
      token.attrJoin('class', 'code-line');
    }
  }
});

// 原始 HTML 块和公式块的渲染结果不带属性，在前面放一个零高度的行号标记。
const marker = (token) => (token.map ? `<div class="code-line line-marker" data-line="${token.map[0]}"></div>` : '');
for (const type of ['html_block', 'math_block', 'math_block_eqno']) {
  const original = md.renderer.rules[type];
  md.renderer.rules[type] = (tokens, idx, options, env, self) =>
    marker(tokens[idx]) + (original ? original(tokens, idx, options, env, self) : tokens[idx].content);
}

const defaultFence = md.renderer.rules.fence;
md.renderer.rules.fence = (tokens, idx, options, env, self) => {
  const token = tokens[idx];
  const lang = token.info.trim().split(/\s+/)[0];
  const line = token.map ? ` data-line="${token.map[0]}"` : '';
  if (lang === 'mermaid') {
    // 源码放在文本节点里。不能放进属性：DOMPurify 会删掉值里含有「-->」的属性，而那正是 Mermaid 的箭头。
    return `<div class="mermaid-block code-line"${line}>`
      + `<pre class="mermaid-pending">${escapeHtml(token.content)}</pre></div>\n`;
  }
  if (lang === 'math') { // GitHub 的 ```math 写法
    return `<div class="math-block code-line"${line}>`
      + katex.renderToString(token.content, { displayMode: true, throwOnError: false }) + '</div>\n';
  }
  return defaultFence(tokens, idx, options, env, self);
};

// YAML 头渲染成竖向双列键-值表，移动端与窄屏下避免多列挤成两字一行。
function yamlValueToHtml(value) {
  if (value === null || value === undefined) return '';
  if (Array.isArray(value)) {
    if (value.every((v) => v === null || typeof v !== 'object')) return escapeHtml(value.join('、'));
    return '<table><tbody>' + value.map((v) => `<tr><td>${yamlValueToHtml(v)}</td></tr>`).join('') + '</tbody></table>';
  }
  if (typeof value === 'object') {
    const keys = Object.keys(value);
    return '<table><tbody>'
      + keys.map((k) => `<tr><th>${escapeHtml(k)}</th><td>${yamlValueToHtml(value[k])}</td></tr>`).join('')
      + '</tbody></table>';
  }
  if (value instanceof Date) return escapeHtml(value.toISOString().slice(0, 10));
  return escapeHtml(String(value));
}
md.renderer.rules.front_matter = (tokens, idx) => {
  const raw = tokens[idx].meta || '';
  let data;
  try { data = parseYaml(raw); } catch (e) { data = null; }
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    return `<pre class="frontmatter code-line" data-line="0"><code>${escapeHtml(raw)}</code></pre>\n`;
  }
  const keys = Object.keys(data);
  if (!keys.length) return '';
  return '<table class="frontmatter code-line" data-line="0"><tbody>'
    + keys.map((k) => `<tr><th>${escapeHtml(k)}</th><td>${yamlValueToHtml(data[k])}</td></tr>`).join('')
    + '</tbody></table>\n';
};

// 过滤规则：在 GitHub 的白名单之外，额外放行本地音视频。
const PURIFY = {
  ADD_TAGS: ['video', 'audio', 'source', 'track'],
  ADD_ATTR: ['controls', 'loop', 'muted', 'poster', 'preload', 'playsinline', 'target', 'data-line'],
  FORBID_TAGS: ['style', 'form'],
};

function toHtml(markdown) {
  return DOMPurify.sanitize(md.render(markdown), PURIFY);
}

// 生成适合粘贴到备忘录 / 邮件等外部 App 的干净富文本 HTML：剥离 KaTeX 的双重 DOM，保留可读公式源码。
function toRichTextHtml(markdown) {
  const host = document.createElement('div');
  host.innerHTML = toHtml(markdown);
  for (const display of host.querySelectorAll('.katex-display')) {
    const ann = display.querySelector('annotation[encoding="application/x-tex"]');
    const tex = (ann ? ann.textContent : display.textContent || '').trim();
    const pre = document.createElement('pre');
    const code = document.createElement('code');
    code.textContent = tex;
    pre.appendChild(code);
    display.replaceWith(pre);
  }
  for (const inline of host.querySelectorAll('.katex')) {
    const ann = inline.querySelector('annotation[encoding="application/x-tex"]');
    const tex = (ann ? ann.textContent : inline.textContent || '').trim();
    const code = document.createElement('code');
    code.textContent = tex;
    inline.replaceWith(code);
  }
  for (const markerEl of host.querySelectorAll('.line-marker')) markerEl.remove();
  return host.innerHTML;
}

// ---------- Mermaid：只在文档里出现时才加载 ----------

// 页面之后会用 <base> 指向文档所在目录，所以这里先把自带资源的地址解析成绝对地址。
const MERMAID_URL = new URL('vendor/mermaid.min.js', (document.currentScript && document.currentScript.src) || location.href).href;
let mermaidLoading = null;
function loadMermaid() {
  if (!mermaidLoading) {
    mermaidLoading = new Promise((resolve, reject) => {
      const s = document.createElement('script');
      s.src = MERMAID_URL;
      s.onload = () => resolve(window.mermaid);
      s.onerror = () => reject(new Error('mermaid 加载失败'));
      document.head.appendChild(s);
    });
  }
  return mermaidLoading;
}
const isDark = () => window.matchMedia('(prefers-color-scheme: dark)').matches;
let mermaidSeq = 0;
function naturalSvgWidth(svg) {
  const vb = svg.getAttribute('viewBox');
  if (vb) {
    const parts = vb.trim().split(/[\s,]+/).map(Number);
    if (parts.length === 4 && Number.isFinite(parts[2]) && parts[2] > 0) return parts[2];
  }
  const rawW = svg.getAttribute('width') || '';
  if (rawW && !rawW.includes('%')) {
    const n = parseFloat(rawW);
    if (Number.isFinite(n) && n > 0) return n;
  }
  try {
    const box = svg.getBBox();
    if (box && box.width > 0) return box.width;
  } catch (e) { /* 忽略不可测量场景 */ }
  return 0;
}

function fitMermaidBlock(block) {
  const svg = block.querySelector('svg');
  if (!svg) return;
  const naturalW = block.__naturalWidth || naturalSvgWidth(svg);
  block.__naturalWidth = naturalW;
  const containerW = block.clientWidth || (document.getElementById('content') && document.getElementById('content').clientWidth) || window.innerWidth;
  if (naturalW > containerW * 1.2) {
    // 大图保持可读字号并开启横向滚动，不再被强行缩成蚂蚁大小
    block.classList.add('mermaid-wide');
    svg.style.width = `${Math.round(naturalW)}px`;
    svg.style.maxWidth = 'none';
    svg.style.height = 'auto';
  } else {
    block.classList.remove('mermaid-wide');
    svg.style.width = '';
    svg.style.maxWidth = '100%';
    svg.style.height = 'auto';
  }
}

async function renderMermaid(root) {
  const blocks = root.querySelectorAll('.mermaid-block');
  if (!blocks.length) return 0;
  const mermaid = await loadMermaid();
  mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: isDark() ? 'dark' : 'default' });
  for (const block of blocks) {
    const pending = block.querySelector('pre.mermaid-pending');
    const source = pending ? pending.textContent : (block.__source || '');
    block.__source = source;
    try {
      const { svg } = await mermaid.render('mmd-' + (mermaidSeq++), source);
      block.innerHTML = svg;
      block.classList.add('mermaid-done');
      block.__naturalWidth = 0;
      fitMermaidBlock(block);
    } catch (e) {
      block.innerHTML = `<pre class="mermaid-error">${escapeHtml(String((e && e.message) || e))}</pre>`;
    }
  }
  return blocks.length;
}

window.addEventListener('resize', () => {
  for (const block of document.querySelectorAll('.mermaid-block.mermaid-done')) {
    fitMermaidBlock(block);
  }
});

const darkSchemeQuery = window.matchMedia('(prefers-color-scheme: dark)');
if (darkSchemeQuery && typeof darkSchemeQuery.addEventListener === 'function') {
  darkSchemeQuery.addEventListener('change', () => {
    const root = document.getElementById('content');
    if (root && root.querySelector('.mermaid-block')) {
      renderMermaid(root);
    }
  });
}

// ---------- 与宿主通信 ----------

function post(message) {
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.preview;
  if (handler) handler.postMessage(message);
  else if (window.parent !== window) window.parent.postMessage(Object.assign({ source: 'mdpreview' }, message), '*');
}

// ---------- 滚动同步 ----------

function lineElements() {
  const out = [];
  for (const el of document.querySelectorAll('[data-line]')) {
    const line = Number(el.getAttribute('data-line'));
    if (!Number.isNaN(line)) out.push({ el, line });
  }
  return out;
}
const topOf = (el) => el.getBoundingClientRect().top + window.scrollY;

let ignoreScrollUntil = 0;
let scrollAnchorOffset = 0;
let lastReportedScrollY = 0;

// line 可以带小数：12.5 表示第 12 行与下一个标记行之间的一半。
function scrollToLine(line) {
  const items = lineElements();
  if (!items.length) return;
  let previous = null;
  let next = null;
  for (const item of items) {
    if (item.line <= line) previous = item;
    else { next = item; break; }
  }
  let y = 0;
  if (previous) {
    y = topOf(previous.el);
    if (next && next.line > previous.line) {
      y += ((line - previous.line) / (next.line - previous.line)) * (topOf(next.el) - y);
    }
  }
  const targetY = Math.max(0, y - scrollAnchorOffset);
  ignoreScrollUntil = performance.now() + 260;
  lastReportedScrollY = targetY;
  window.scrollTo(0, targetY);
}

// 反方向：当前滚动位置对应源码的哪一行（带小数）。
function topLine() {
  const items = lineElements();
  if (!items.length) return 0;
  const y = window.scrollY + scrollAnchorOffset;
  let previous = null;
  let next = null;
  for (const item of items) {
    if (topOf(item.el) <= y + 0.5) previous = item;
    else { next = item; break; }
  }
  if (!previous) return 0;
  if (!next || next.line === previous.line) return previous.line;
  const a = topOf(previous.el);
  const b = topOf(next.el);
  return previous.line + (b > a ? (y - a) / (b - a) : 0) * (next.line - previous.line);
}

let scrollRaf = 0;
window.addEventListener('scroll', () => {
  if (performance.now() < ignoreScrollUntil) {
    lastReportedScrollY = window.scrollY;
    return;
  }
  if (scrollRaf) return;
  scrollRaf = requestAnimationFrame(() => {
    scrollRaf = 0;
    const currentY = window.scrollY;
    const deltaY = currentY - lastReportedScrollY;
    lastReportedScrollY = currentY;
    post({
      type: 'scroll',
      line: topLine(),
      y: currentY,
      deltaY,
      isAtTop: currentY <= 4,
    });
  });
}, { passive: true });

// 链接点按交给宿主决定：仓库内链接开新标签页，外部链接交给系统。
document.addEventListener('click', (event) => {
  const a = event.target.closest && event.target.closest('a[href]');
  if (!a) return;
  const href = a.getAttribute('href');
  event.preventDefault();
  if (href.startsWith('#')) { // 页内锚点（脚注、标题）：设置了 <base> 后不能交给默认行为
    let target = null;
    try { target = document.getElementById(decodeURIComponent(href.slice(1))); } catch (e) { /* 忽略非法编码 */ }
    if (target) {
      const targetY = Math.max(0, topOf(target) - scrollAnchorOffset);
      window.scrollTo({ top: targetY, behavior: 'smooth' });
    }
    return;
  }
  post({ type: 'link', href });
});

// ---------- 对外接口 ----------

async function render(markdown, options) {
  const t0 = performance.now();
  const root = document.getElementById('content');
  root.innerHTML = toHtml(markdown);
  const htmlMs = performance.now() - t0;
  if (options && typeof options.line === 'number') scrollToLine(options.line);
  const t1 = performance.now();
  const diagrams = await renderMermaid(root);
  const stats = {
    type: 'rendered',
    htmlMs: Math.round(htmlMs * 10) / 10,
    mermaidMs: Math.round((performance.now() - t1) * 10) / 10,
    diagrams,
    chars: markdown.length,
  };
  if (diagrams && options && typeof options.line === 'number') scrollToLine(options.line);
  post(stats);
  return stats;
}

window.MDPreview = {
  render,
  toHtml,
  toRichTextHtml,
  scrollToLine,
  topLine,
  // 文档所在目录的 URL，相对路径的图片、音视频据此解析
  setBase(url) {
    let base = document.querySelector('base');
    if (!base) { base = document.createElement('base'); document.head.prepend(base); }
    base.href = url;
  },
  // 与编辑器正文字号保持一致
  setFontSize(px) {
    const size = Number(px);
    if (Number.isFinite(size) && size >= 11 && size <= 32) {
      document.documentElement.style.setProperty('--mdmde-font-size', `${size}px`);
    }
  },
  // 顶部与底部悬浮玻璃栏穿透留白；anchorOffset 控制滚到指定源码行时的顶部避让
  setContentInsets(top, bottom, anchorOffset) {
    const t = Math.max(0, Number(top) || 0);
    const b = Math.max(0, Number(bottom) || 0);
    scrollAnchorOffset = Math.max(0, Number(anchorOffset !== undefined ? anchorOffset : t) || 0);
    document.documentElement.style.setProperty('--mdmde-top-inset', `${t}px`);
    document.documentElement.style.setProperty('--mdmde-bottom-inset', `max(60vh, ${Math.round(b + 80)}px)`);
  },
  // 纯黑（OLED）只在深色下生效；浅色 / 深色本身跟随系统（WKWebView 可由原生端强制）
  setOLED(on) { document.documentElement.toggleAttribute('data-oled', !!on); },
};

// 浏览器演示页用 postMessage 驱动；WKWebView 里直接 evaluateJavaScript 调用 MDPreview。
window.addEventListener('message', (event) => {
  const m = event.data || {};
  if (m.type === 'render') render(m.markdown, m.options);
  else if (m.type === 'scrollToLine') scrollToLine(m.line);
  else if (m.type === 'setOLED') window.MDPreview.setOLED(m.on);
  else if (m.type === 'setBase') window.MDPreview.setBase(m.url);
  else if (m.type === 'setFontSize') window.MDPreview.setFontSize(m.px);
  else if (m.type === 'setContentInsets') window.MDPreview.setContentInsets(m.top, m.bottom, m.anchorOffset);
});

post({ type: 'ready' });
