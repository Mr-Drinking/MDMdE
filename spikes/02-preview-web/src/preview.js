/*!
 * SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 Mr. Drinking.
 * Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
 */
// 预览页的全部逻辑：Markdown → HTML（带源码行号）→ 过滤 → MathJax 公式 / Mermaid 图表 → 滚动同步。
// 原生端通过 window.MDPreview 调用；页面通过 webkit.messageHandlers.preview 回传消息。
import MarkdownIt from 'markdown-it';
import footnote from 'markdown-it-footnote';
import taskLists from 'markdown-it-task-lists';
import frontMatter from 'markdown-it-front-matter';
import alertsPlugin from 'markdown-it-github-alerts';
import hljs from 'highlight.js/lib/common';
import DOMPurify from 'dompurify';
import { parse as parseYaml } from 'yaml';
import { loadMathJax } from './mathjax.mjs';

const pick = (m) => (m && m.default) || m;
const escapeHtml = (s) => String(s)
  .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

// ---------- 数学公式解析插件（与 GitHub / Obsidian / LaTeX 高度兼容，交由 MathJax 渲染） ----------

const isWs = (code) => code === 0x20 || code === 0x09 || code === 0x0A || code === 0x0D;
const isDigit = (code) => code >= 0x30 && code <= 0x39;
const hasOddLeadingBackslashes = (str, idx) => {
  let count = 0;
  for (let i = idx - 1; i >= 0 && str.charCodeAt(i) === 0x5C; i--) count++;
  return (count & 1) === 1;
};

const BARE_MATH_ENVS = new Set([
  'equation', 'equation*', 'align', 'align*', 'aligned', 'alignat', 'alignat*',
  'gather', 'gather*', 'gathered', 'multline', 'multline*', 'eqnarray', 'eqnarray*',
  'flalign', 'flalign*', 'split', 'cases', 'dcases', 'rcases',
  'matrix', 'pmatrix', 'bmatrix', 'Bmatrix', 'vmatrix', 'Vmatrix',
  'CD', 'subequations', 'empheq',
]);

function mathPlugin(md) {
  function mathBlock(state, startLine, endLine, silent) {
    if (state.sCount[startLine] - state.blkIndent >= 4) return false;
    const pos = state.bMarks[startLine] + state.tShift[startLine];
    const max = state.eMarks[startLine];
    const firstLine = state.src.slice(pos, max);

    // 1. $$ ... $$ 与 \[ ... \]（支持单行、多行、紧接正文段落且无需前面空行）
    let openDelim = null;
    let closeDelim = null;
    if (firstLine.startsWith('$$')) {
      openDelim = '$$';
      closeDelim = '$$';
    } else if (firstLine.startsWith('\\[')) {
      openDelim = '\\[';
      closeDelim = '\\]';
    }

    if (openDelim) {
      const rest = firstLine.slice(openDelim.length);
      const trimmedRest = rest.trimEnd();
      if (trimmedRest.length >= closeDelim.length && trimmedRest.endsWith(closeDelim)) {
        const closePos = trimmedRest.length - closeDelim.length;
        if (!hasOddLeadingBackslashes(trimmedRest, closePos)) {
          const inner = trimmedRest.slice(0, closePos).trim();
          if (inner.length > 0) {
            if (silent) return true;
            const token = state.push('math_block', 'div', 0);
            token.block = true;
            token.content = inner;
            token.map = [startLine, startLine + 1];
            token.markup = openDelim;
            state.line = startLine + 1;
            return true;
          }
        }
      }

      let nextLine = startLine + 1;
      let closingLineText = null;
      for (; nextLine < endLine; nextLine++) {
        if (state.sCount[nextLine] < state.blkIndent) break;
        const lPos = state.bMarks[nextLine] + state.tShift[nextLine];
        const lMax = state.eMarks[nextLine];
        const lineStr = state.src.slice(lPos, lMax);
        const trimmed = lineStr.trimEnd();
        if (trimmed.endsWith(closeDelim)) {
          const closePos = trimmed.length - closeDelim.length;
          if (!hasOddLeadingBackslashes(trimmed, closePos)) {
            closingLineText = trimmed.slice(0, closePos);
            break;
          }
        }
      }
      if (closingLineText === null) return false;
      if (silent) return true;

      const bodyLines = [];
      if (rest.trim().length > 0) bodyLines.push(rest);
      if (nextLine > startLine + 1) {
        bodyLines.push(state.getLines(startLine + 1, nextLine, state.blkIndent, false));
      }
      if (closingLineText.trim().length > 0) bodyLines.push(closingLineText);

      const token = state.push('math_block', 'div', 0);
      token.block = true;
      token.content = bodyLines.join('\n').trim();
      token.map = [startLine, nextLine + 1];
      token.markup = openDelim;
      state.line = nextLine + 1;
      return true;
    }

    // 2. 裸 LaTeX 数学环境 \begin{align} ... \end{align}
    const envMatch = firstLine.match(/^\\begin\{([A-Za-z*]+)\}/);
    if (envMatch && BARE_MATH_ENVS.has(envMatch[1])) {
      const endTag = `\\end{${envMatch[1]}}`;
      if (firstLine.includes(endTag)) {
        if (silent) return true;
        const token = state.push('math_block', 'div', 0);
        token.block = true;
        token.content = firstLine.trim();
        token.map = [startLine, startLine + 1];
        token.markup = envMatch[1];
        state.line = startLine + 1;
        return true;
      }

      let nextLine = startLine + 1;
      let found = false;
      for (; nextLine < endLine; nextLine++) {
        if (state.sCount[nextLine] < state.blkIndent) break;
        const lPos = state.bMarks[nextLine] + state.tShift[nextLine];
        const lMax = state.eMarks[nextLine];
        if (state.src.slice(lPos, lMax).includes(endTag)) {
          found = true;
          break;
        }
      }
      if (!found) return false;
      if (silent) return true;

      const token = state.push('math_block', 'div', 0);
      token.block = true;
      token.content = state.getLines(startLine, nextLine + 1, state.blkIndent, false).trim();
      token.map = [startLine, nextLine + 1];
      token.markup = envMatch[1];
      state.line = nextLine + 1;
      return true;
    }

    return false;
  }

  function mathInline(state, silent) {
    const pos = state.pos;
    const max = state.posMax;
    const src = state.src;
    const ch = src.charCodeAt(pos);

    // 1. LaTeX 行内 \( ... \) 与行间 \[ ... \]
    if (ch === 0x5C && pos + 1 < max) {
      const next = src.charCodeAt(pos + 1);
      if (next === 0x28 || next === 0x5B) { // '(' 或 '['
        const isDisplay = next === 0x5B;
        const closeCode = isDisplay ? 0x5D : 0x29; // ']' 或 ')'
        let j = pos + 2;
        while (j + 1 < max) {
          if (src.charCodeAt(j) === 0x5C) {
            if (src.charCodeAt(j + 1) === closeCode) {
              const content = src.slice(pos + 2, j).trim();
              if (!content) return false;
              if (!silent) {
                const token = state.push(isDisplay ? 'math_inline_display' : 'math_inline', 'math', 0);
                token.markup = isDisplay ? '\\[' : '\\(';
                token.content = content;
              }
              state.pos = j + 2;
              return true;
            }
            j += 2;
            continue;
          }
          j += 1;
        }
        return false;
      }
      return false;
    }

    if (ch !== 0x24) return false; // '$'

    // 2. 段内 $$ ... $$
    if (pos + 1 < max && src.charCodeAt(pos + 1) === 0x24) {
      let j = pos + 2;
      while (j + 1 < max) {
        if (src.charCodeAt(j) === 0x5C) {
          j += 2;
          continue;
        }
        if (src.charCodeAt(j) === 0x24 && src.charCodeAt(j + 1) === 0x24) {
          const content = src.slice(pos + 2, j).trim();
          if (!content) return false;
          if (!silent) {
            const token = state.push('math_inline_display', 'math', 0);
            token.markup = '$$';
            token.content = content;
          }
          state.pos = j + 2;
          return true;
        }
        j += 1;
      }
      return false;
    }

    // 3. 行内 $ ... $（紧邻中文无需空格；避开 $5 和 $10 价格误判）
    if (pos + 1 >= max || isWs(src.charCodeAt(pos + 1))) return false;
    let j = pos + 1;
    while (j < max) {
      const c = src.charCodeAt(j);
      if (c === 0x5C) {
        j += 2;
        continue;
      }
      if (c === 0x24) {
        if (j === pos + 1 || isWs(src.charCodeAt(j - 1))) return false;
        if (j + 1 < max && isDigit(src.charCodeAt(j + 1))) return false;
        const content = src.slice(pos + 1, j);
        if (!silent) {
          const token = state.push('math_inline', 'math', 0);
          token.markup = '$';
          token.content = content;
        }
        state.pos = j + 1;
        return true;
      }
      j += 1;
    }
    return false;
  }

  md.block.ruler.after('blockquote', 'math_block', mathBlock, {
    alt: ['paragraph', 'reference', 'blockquote', 'list'],
  });
  md.inline.ruler.before('escape', 'math_inline', mathInline);

  // TeX 源码放在文本节点里而非 HTML 属性里，彻底避开 DOMPurify 过滤属性值中 --> 或 < 的坑。
  md.renderer.rules.math_inline = (tokens, idx) =>
    `<span class="math-inline"><code class="math-tex">${escapeHtml(tokens[idx].content)}</code></span>`;
  md.renderer.rules.math_inline_display = (tokens, idx) =>
    `<span class="math-block math-inline-block"><code class="math-tex">${escapeHtml(tokens[idx].content)}</code></span>`;
  md.renderer.rules.math_block = (tokens, idx) => {
    const token = tokens[idx];
    const line = token.map ? ` data-line="${token.map[0]}"` : '';
    return `<div class="math-block code-line"${line}><pre class="math-tex">${escapeHtml(token.content)}</pre></div>\n`;
  };
}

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
  .use(mathPlugin);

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

// GitHub 风格标题锚点 ID，让页内目录 `#标题` 链接可精准跳转（同名标题顺延 -1、-2）。
function slugifyHeading(text) {
  return String(text || '')
    .trim()
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\s_-]/gu, '')
    .replace(/\s+/g, '-');
}
md.core.ruler.push('heading_anchors', (state) => {
  const seen = new Map();
  const tokens = state.tokens;
  for (let i = 0; i < tokens.length; i++) {
    if (tokens[i].type !== 'heading_open' || tokens[i].attrGet('id')) continue;
    const inline = tokens[i + 1];
    if (!inline || inline.type !== 'inline') continue;
    const plain = (inline.children || [])
      .filter((t) => t.type === 'text' || t.type === 'code_inline')
      .map((t) => t.content)
      .join('');
    const base = slugifyHeading(plain);
    if (!base) continue;
    const count = seen.get(base) || 0;
    seen.set(base, count + 1);
    tokens[i].attrSet('id', count === 0 ? base : `${base}-${count}`);
  }
});

// 原始 HTML 块的渲染结果不带属性，在前面放一个零高度的行号标记。
const marker = (token) => (token.map ? `<div class="code-line line-marker" data-line="${token.map[0]}"></div>` : '');
{
  const original = md.renderer.rules.html_block;
  md.renderer.rules.html_block = (tokens, idx, options, env, self) =>
    marker(tokens[idx]) + (original ? original(tokens, idx, options, env, self) : tokens[idx].content);
}

const defaultFence = md.renderer.rules.fence;
md.renderer.rules.fence = (tokens, idx, options, env, self) => {
  const token = tokens[idx];
  const lang = token.info.trim().split(/\s+/)[0].toLowerCase();
  const line = token.map ? ` data-line="${token.map[0]}"` : '';
  if (lang === 'mermaid') {
    // 源码放在文本节点里。不能放进属性：DOMPurify 会删掉值里含有「-->」的属性，而那正是 Mermaid 的箭头。
    return `<div class="mermaid-block code-line"${line}>`
      + `<pre class="mermaid-pending">${escapeHtml(token.content)}</pre></div>\n`;
  }
  if (lang === 'math') { // GitHub 的 ```math 写法
    return `<div class="math-block code-line"${line}>`
      + `<pre class="math-tex">${escapeHtml(token.content.trim())}</pre></div>\n`;
  }
  return defaultFence(tokens, idx, options, env, self);
};

// YAML 头渲染成竖向双列键-值表，移动端与窄屏下避免多列挤成两字一行。
// 限制最大嵌套深度并检测循环别名引用，防止恶意或手误循环锚点引发栈溢出。
const MAX_YAML_DEPTH = 12;
function yamlValueToHtml(value, ancestors = new WeakSet(), depth = 0) {
  if (value === null || value === undefined) return '';
  if (value instanceof Date) return escapeHtml(value.toISOString().slice(0, 10));
  if (typeof value === 'object') {
    if (depth >= MAX_YAML_DEPTH || ancestors.has(value)) return '…';
    ancestors.add(value);
    try {
      if (Array.isArray(value)) {
        if (value.every((v) => v === null || typeof v !== 'object')) return escapeHtml(value.join('、'));
        return '<table><tbody>'
          + value.map((v) => `<tr><td>${yamlValueToHtml(v, ancestors, depth + 1)}</td></tr>`).join('')
          + '</tbody></table>';
      }
      const keys = Object.keys(value);
      return '<table><tbody>'
        + keys.map((k) => `<tr><th>${escapeHtml(k)}</th><td>${yamlValueToHtml(value[k], ancestors, depth + 1)}</td></tr>`).join('')
        + '</tbody></table>';
    } finally {
      ancestors.delete(value);
    }
  }
  return escapeHtml(String(value));
}
md.renderer.rules.front_matter = (tokens, idx) => {
  const raw = tokens[idx].meta || '';
  const fallback = `<pre class="frontmatter code-line" data-line="0"><code>${escapeHtml(raw)}</code></pre>\n`;
  let data;
  try { data = parseYaml(raw); } catch (e) { data = null; }
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    return fallback;
  }
  const keys = Object.keys(data);
  if (!keys.length) return '';
  try {
    const ancestors = new WeakSet([data]);
    return '<table class="frontmatter code-line" data-line="0"><tbody>'
      + keys.map((k) => `<tr><th>${escapeHtml(k)}</th><td>${yamlValueToHtml(data[k], ancestors, 1)}</td></tr>`).join('')
      + '</tbody></table>\n';
  } catch (e) {
    return fallback;
  }
};

// 过滤规则：在 GitHub 的白名单之外，额外放行本地音视频；禁用 style/autoplay 与伪装表单控件。
const PURIFY = {
  ADD_TAGS: ['video', 'audio', 'source', 'track'],
  ADD_ATTR: ['controls', 'loop', 'muted', 'poster', 'preload', 'playsinline', 'target', 'data-line'],
  FORBID_TAGS: ['style', 'form', 'button', 'select', 'textarea', 'iframe', 'object', 'embed'],
  FORBID_ATTR: ['style', 'autoplay'],
};

let purifyHooksInstalled = false;
function ensurePurifyHooks() {
  if (purifyHooksInstalled) return;
  purifyHooksInstalled = true;
  DOMPurify.addHook('uponSanitizeElement', (node) => {
    if (!node || !node.tagName) return;
    if (node.tagName.toUpperCase() === 'INPUT') {
      const type = (node.getAttribute('type') || '').toLowerCase();
      const isTaskCheckbox = type === 'checkbox'
        && node.classList
        && node.classList.contains('task-list-item-checkbox');
      if (!isTaskCheckbox) {
        node.remove();
      } else {
        node.setAttribute('disabled', '');
      }
    }
  });
}

function toHtml(markdown) {
  ensurePurifyHooks();
  return DOMPurify.sanitize(md.render(markdown), PURIFY);
}

// 生成适合粘贴到备忘录 / 邮件等外部 App 的干净富文本 HTML：公式保留可读源码。
function toRichTextHtml(markdown) {
  const host = document.createElement('div');
  host.innerHTML = toHtml(markdown);
  for (const block of host.querySelectorAll('.math-block')) {
    const src = block.querySelector('.math-tex');
    const tex = (src ? src.textContent : block.textContent || '').trim();
    const pre = document.createElement('pre');
    const code = document.createElement('code');
    code.textContent = tex;
    pre.appendChild(code);
    block.replaceWith(pre);
  }
  for (const inline of host.querySelectorAll('.math-inline')) {
    const src = inline.querySelector('.math-tex');
    const tex = (src ? src.textContent : inline.textContent || '').trim();
    const code = document.createElement('code');
    code.textContent = tex;
    inline.replaceWith(code);
  }
  for (const markerEl of host.querySelectorAll('.line-marker')) markerEl.remove();
  return host.innerHTML;
}

// ---------- MathJax 4（Apache-2.0，SVG 输出、NewCM 字形，只在文档里出现公式时才加载） ----------

// 页面之后会用 <base> 指向文档所在目录，所以这里先把自带资源的地址解析成绝对地址。
const SCRIPT_BASE = (document.currentScript && document.currentScript.src) || location.href;

const MAX_MATH_CACHE = 256;
const MAX_MATH_ITEMS = 400;
const mathCache = new Map();

function cacheGet(map, key) {
  if (!map.has(key)) return undefined;
  const val = map.get(key);
  map.delete(key);
  map.set(key, val);
  return val;
}

function cacheSet(map, key, val, limit) {
  if (map.has(key)) map.delete(key);
  map.set(key, val);
  if (map.size > limit) {
    const firstKey = map.keys().next().value;
    map.delete(firstKey);
  }
}

// v4 的字形分块按需加载，\ce 等扩展也是用到才加载：同步的 tex2svg 遇到没加载的部分会抛出「重试」，
// 只能用 tex2svgPromise。MathJax 自己会把并发的转换排成队，这里不用再串起来。
async function renderSingleMathNode(MJ, el, gen) {
  if (el.classList.contains('math-done')) return false;
  const srcEl = el.querySelector('.math-tex');
  const tex = srcEl ? srcEl.textContent : (el.__tex || '');
  el.__tex = tex;
  const display = el.classList.contains('math-block');
  const cacheKey = `${display ? 'D' : 'I'}:${tex}`;
  const cached = cacheGet(mathCache, cacheKey);
  if (cached !== undefined) {
    el.innerHTML = cached;
    el.classList.add('math-done');
    return true;
  }
  try {
    const mjx = await MJ.tex2svgPromise(tex, { display });
    if (gen !== renderGeneration || !el.isConnected) return false;
    el.replaceChildren(mjx);
    el.classList.add('math-done');
    cacheSet(mathCache, cacheKey, el.innerHTML, MAX_MATH_CACHE);
    return true;
  } catch (e) {
    if (gen !== renderGeneration || !el.isConnected) return false;
    el.innerHTML = `<code class="math-error">${escapeHtml(tex)}</code>`;
    el.classList.add('math-done');
    return false;
  }
}

let mathObserver = null;

async function renderMath(root, gen) {
  if (mathObserver) {
    mathObserver.disconnect();
    mathObserver = null;
  }
  const allNodes = Array.from(root.querySelectorAll('.math-inline, .math-block'));
  if (!allNodes.length) return 0;
  const nodes = allNodes.slice(0, MAX_MATH_ITEMS);
  for (let k = MAX_MATH_ITEMS; k < allNodes.length; k++) {
    allNodes[k].classList.add('math-error');
  }
  const MJ = await loadMathJax(SCRIPT_BASE);
  if (gen !== renderGeneration) return 0;
  if (typeof MJ.texReset === 'function') MJ.texReset();

  if (nodes.length <= 24 || typeof IntersectionObserver !== 'function') {
    const done = await Promise.all(nodes.map((el) => renderSingleMathNode(MJ, el, gen)));
    return done.filter(Boolean).length;
  }

  // 公式很多时优先渲染视口附近元素，其余由 IntersectionObserver 按需渲染，避免阻塞内存
  const vh = window.innerHeight || 900;
  const visible = [];
  const pending = [];
  for (const el of nodes) {
    const rect = el.getBoundingClientRect();
    if (rect.top < vh * 1.6 && rect.bottom > -vh * 0.5) visible.push(el);
    else pending.push(el);
  }
  const done = await Promise.all(visible.map((el) => renderSingleMathNode(MJ, el, gen)));
  if (gen !== renderGeneration) return 0;
  if (pending.length) {
    const observer = new IntersectionObserver((entries) => {
      if (gen !== renderGeneration) {
        observer.disconnect();
        return;
      }
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        observer.unobserve(entry.target);
        renderSingleMathNode(MJ, entry.target, gen);
      }
    }, { rootMargin: '800px 0px' });
    mathObserver = observer;
    for (const el of pending) observer.observe(el);
  }
  return done.filter(Boolean).length;
}

// ---------- Mermaid：只在文档里出现时才加载（沿用 Mermaid 自身样式，不额外放按钮交互） ----------

const MERMAID_URL = new URL('vendor/mermaid.min.js', SCRIPT_BASE).href;
let mermaidLoading = null;
function loadMermaid() {
  if (!mermaidLoading) {
    mermaidLoading = new Promise((resolve, reject) => {
      const s = document.createElement('script');
      s.src = MERMAID_URL;
      s.onload = () => resolve(window.mermaid);
      s.onerror = () => {
        mermaidLoading = null;
        reject(new Error('mermaid 加载失败'));
      };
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
  return 0;
}

const MAX_MERMAID_CACHE = 64;
const MAX_MERMAID_ITEMS = 40;
const mermaidCache = new Map();
let mermaidObserver = null;

function applyMermaidSvgSizing(block) {
  const svgEl = block.querySelector('svg');
  if (svgEl) {
    const nat = naturalSvgWidth(svgEl);
    svgEl.removeAttribute('height');
    svgEl.style.width = '100%';
    svgEl.style.height = 'auto';
    svgEl.style.maxWidth = nat > 0 ? `min(100%, ${Math.ceil(nat)}px)` : '100%';
  }
}

let mermaidRenderQueue = Promise.resolve();
function enqueueMermaidRender(task) {
  const next = mermaidRenderQueue.then(task, task);
  mermaidRenderQueue = next.catch(() => {});
  return next;
}

async function renderSingleMermaidBlock(mermaid, block, theme, gen) {
  if (gen !== undefined && gen !== renderGeneration) return false;
  const pending = block.querySelector('pre.mermaid-pending');
  const source = pending ? pending.textContent : (block.__source || '');
  block.__source = source;
  const cacheKey = `${theme}:${source}`;
  const cached = cacheGet(mermaidCache, cacheKey);
  if (cached !== undefined) {
    block.innerHTML = cached;
    block.classList.add('mermaid-done');
    applyMermaidSvgSizing(block);
    return true;
  }
  return enqueueMermaidRender(async () => {
    if (gen !== undefined && gen !== renderGeneration) return false;
    const rechecked = cacheGet(mermaidCache, cacheKey);
    if (rechecked !== undefined) {
      block.innerHTML = rechecked;
      block.classList.add('mermaid-done');
      applyMermaidSvgSizing(block);
      return true;
    }
    try {
      const { svg } = await mermaid.render('mmd-' + (mermaidSeq++), source);
      if (gen !== undefined && gen !== renderGeneration) return false;
      block.innerHTML = svg;
      block.classList.add('mermaid-done');
      applyMermaidSvgSizing(block);
      cacheSet(mermaidCache, cacheKey, block.innerHTML, MAX_MERMAID_CACHE);
      return true;
    } catch (e) {
      block.innerHTML = `<pre class="mermaid-error">${escapeHtml(String((e && e.message) || e))}</pre>`;
      return false;
    }
  });
}

async function renderMermaid(root, gen) {
  if (mermaidObserver) {
    mermaidObserver.disconnect();
    mermaidObserver = null;
  }
  const allBlocks = Array.from(root.querySelectorAll('.mermaid-block'));
  if (!allBlocks.length) return 0;
  const blocks = allBlocks.slice(0, MAX_MERMAID_ITEMS);
  for (let k = MAX_MERMAID_ITEMS; k < allBlocks.length; k++) {
    allBlocks[k].innerHTML = '<pre class="mermaid-error">图表数量超出单页上限（40）</pre>';
  }
  const mermaid = await loadMermaid();
  if (gen !== undefined && gen !== renderGeneration) return 0;
  const theme = isDark() ? 'dark' : 'default';
  mermaid.initialize({
    startOnLoad: false,
    securityLevel: 'strict',
    theme,
  });

  if (blocks.length <= 4 || typeof IntersectionObserver !== 'function') {
    for (const block of blocks) {
      await renderSingleMermaidBlock(mermaid, block, theme, gen);
      if (gen !== undefined && gen !== renderGeneration) return 0;
    }
    return blocks.length;
  }

  const vh = window.innerHeight || 900;
  const pending = [];
  for (const block of blocks) {
    const rect = block.getBoundingClientRect();
    if (rect.top < vh * 1.6 && rect.bottom > -vh * 0.5) {
      await renderSingleMermaidBlock(mermaid, block, theme, gen);
    } else {
      pending.push(block);
    }
    if (gen !== undefined && gen !== renderGeneration) return 0;
  }
  if (pending.length) {
    mermaidObserver = new IntersectionObserver((entries) => {
      if (gen !== undefined && gen !== renderGeneration) {
        mermaidObserver?.disconnect();
        return;
      }
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        mermaidObserver?.unobserve(entry.target);
        void renderSingleMermaidBlock(mermaid, entry.target, theme, gen);
      }
    }, { rootMargin: '800px 0px' });
    for (const b of pending) mermaidObserver.observe(b);
  }
  return blocks.length;
}

const darkSchemeQuery = window.matchMedia('(prefers-color-scheme: dark)');
if (darkSchemeQuery && typeof darkSchemeQuery.addEventListener === 'function') {
  darkSchemeQuery.addEventListener('change', () => {
    const root = document.getElementById('content');
    if (root && root.querySelector('.mermaid-block')) {
      renderMermaid(root, renderGeneration);
    }
  });
}

// ---------- 与宿主通信 ----------

function post(message) {
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.preview;
  if (handler) {
    handler.postMessage(message);
    return;
  }
  // 原生容器使用独立 WKContentWorld.defaultClient 时，只向宿主世界派发状态事件（链接点击和滚动由宿主世界直接监听 DOM）
  if (location.protocol === 'mdmde-preview:') {
    document.dispatchEvent(new CustomEvent('mdmde-preview-status', { detail: message }));
  } else if (window.parent !== window) {
    window.parent.postMessage(Object.assign({ source: 'mdpreview' }, message), location.origin);
  }
}

// ---------- 滚动同步 ----------

function lineElements() {
  const out = [];
  for (const el of document.querySelectorAll('[data-line]')) {
    // 脚注区被挪到文末，但其源码行号可能在文稿前部，跳过以保持行号单调递增
    if (el.closest && el.closest('section.footnotes')) continue;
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
  document.documentElement.dataset.ignoreScrollUntil = String(Date.now() + 260);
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
const hasDirectHandler = !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.preview);
const isInNativeWebView = location.protocol === 'mdmde-preview:';

if (hasDirectHandler || !isInNativeWebView) {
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
}

// 链接点按交给宿主决定：拦截 <a>、<area> 与 SVG xlink:href，页内 # 锚点由脚本接管滚动。
document.addEventListener('click', (event) => {
  const targetEl = event.target && event.target.closest ? event.target.closest('a, area') : null;
  if (!targetEl) return;
  const href = targetEl.getAttribute('href')
    || (targetEl.getAttributeNS && targetEl.getAttributeNS('http://www.w3.org/1999/xlink', 'href'))
    || targetEl.getAttribute('xlink:href');
  if (!href) return;
  event.preventDefault();
  if (href.startsWith('#')) { // 页内锚点（脚注、标题）：设置了 <base> 后不能交给默认行为
    let target = null;
    try {
      const id = decodeURIComponent(href.slice(1));
      target = document.getElementById(id)
        || (typeof CSS !== 'undefined' && CSS.escape ? document.querySelector(`[name="${CSS.escape(id)}"]`) : null);
    } catch (e) { /* 忽略非法编码 */ }
    if (target) {
      const targetY = Math.max(0, topOf(target) - scrollAnchorOffset);
      window.scrollTo({ top: targetY, behavior: 'smooth' });
    }
    return;
  }
  if (hasDirectHandler || !isInNativeWebView) {
    post({ type: 'link', href });
  }
});

// ---------- 对外接口 ----------

function countRemoteMedia(root) {
  // 与放行后的 CSP（仅允许 https:）保持一致，并覆盖 <picture><source srcset> 与 SVG image/feImage
  const isRemoteHttpsUrl = (raw) => /^https:\/\//i.test((raw || '').trim());
  let count = 0;
  for (const el of root.querySelectorAll('img[src], video[src], video[poster], audio[src], source[src], track[src]')) {
    if (isRemoteHttpsUrl(el.getAttribute('src')) || isRemoteHttpsUrl(el.getAttribute('poster'))) {
      count += 1;
    }
  }
  for (const el of root.querySelectorAll('img[srcset], source[srcset]')) {
    const srcset = el.getAttribute('srcset') || '';
    if (/https:\/\//i.test(srcset)) count += 1;
  }
  for (const el of root.querySelectorAll('image, feImage')) {
    const href = el.getAttribute('href')
      || (el.getAttributeNS && el.getAttributeNS('http://www.w3.org/1999/xlink', 'href'))
      || el.getAttribute('xlink:href');
    if (isRemoteHttpsUrl(href)) count += 1;
  }
  return count;
}

let renderGeneration = 0;

async function render(markdown, options) {
  const gen = ++renderGeneration;
  const t0 = performance.now();
  const root = document.getElementById('content');
  root.innerHTML = toHtml(markdown);
  const remoteMediaCount = countRemoteMedia(root);
  const htmlMs = performance.now() - t0;
  if (options && typeof options.line === 'number') scrollToLine(options.line);

  const tMath = performance.now();
  const formulas = await renderMath(root, gen);
  if (gen !== renderGeneration) return null;
  const mathMs = performance.now() - tMath;

  const tMmd = performance.now();
  const diagrams = await renderMermaid(root, gen);
  if (gen !== renderGeneration) return null;
  const mermaidMs = performance.now() - tMmd;

  const stats = {
    type: 'rendered',
    htmlMs: Math.round(htmlMs * 10) / 10,
    mathMs: Math.round(mathMs * 10) / 10,
    mermaidMs: Math.round(mermaidMs * 10) / 10,
    formulas,
    diagrams,
    remoteMediaCount,
    chars: markdown.length,
  };
  if ((formulas || diagrams) && options && typeof options.line === 'number') scrollToLine(options.line);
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
  setContentInsets(top, bottom, anchorOffset, left, right) {
    const t = Math.max(0, Number(top) || 0);
    const b = Math.max(0, Number(bottom) || 0);
    document.documentElement.style.setProperty('--mdmde-left-inset', `${Math.max(0, Number(left) || 0)}px`);
    document.documentElement.style.setProperty('--mdmde-right-inset', `${Math.max(0, Number(right) || 0)}px`);
    scrollAnchorOffset = Math.max(0, Number(anchorOffset !== undefined ? anchorOffset : t) || 0);
    document.documentElement.dataset.scrollAnchorOffset = String(scrollAnchorOffset);
    document.documentElement.style.setProperty('--mdmde-top-inset', `${t}px`);
    document.documentElement.style.setProperty('--mdmde-bottom-inset', `max(60vh, ${Math.round(b + 80)}px)`);
  },
  // 纯黑（OLED）只在深色下生效；浅色 / 深色本身跟随系统（WKWebView 可由原生端强制）
  setOLED(on) { document.documentElement.toggleAttribute('data-oled', !!on); },
};

// 仅在 HTTP(S) 浏览器演示页（demo.html）下接收同源父窗口 postMessage；WKWebView 里严格关闭。
if (location.protocol === 'http:' || location.protocol === 'https:') {
  window.addEventListener('message', (event) => {
    if (event.source !== window.parent || event.origin !== location.origin) return;
    const m = event.data || {};
    if (m.type === 'render') render(m.markdown, m.options);
    else if (m.type === 'scrollToLine') scrollToLine(m.line);
    else if (m.type === 'setOLED') window.MDPreview.setOLED(m.on);
    else if (m.type === 'setBase') window.MDPreview.setBase(m.url);
    else if (m.type === 'setFontSize') window.MDPreview.setFontSize(m.px);
    else if (m.type === 'setContentInsets') window.MDPreview.setContentInsets(m.top, m.bottom, m.anchorOffset);
  });
}

post({ type: 'ready' });
