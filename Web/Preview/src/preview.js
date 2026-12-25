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

// 标题锚点，规则同 GitHub（github-slugger）：转小写；只留字母、组合附加符号、十进制数字、连接标点（如 _）、
// 连字符和 ASCII 空格（全角空格、标点、表情都去掉）；空格逐个换成连字符，不合并、不去首尾。
// 同名标题顺延 -1、-2；顺延出来的号和已有的撞了（# a、# a-1、# a）就接着往后数，保证不重复。
// id 带 user-content- 前缀（同 GitHub）：不和外壳的 <article id="content"> 撞名，也不会被 DOMPurify 当成
// DOM Clobbering 删掉（# Links、# Images、# Name 这类标题）。链接照常写不带前缀的 #slug，由 anchorTarget 解析。
const HEADING_ID_PREFIX = 'user-content-';
const SLUG_STRIP = /[^\p{Alphabetic}\p{M}\p{Nd}\p{Pc}\- ]/gu;
const slugifyHeading = (text) => String(text || '').toLowerCase().replace(SLUG_STRIP, '').replace(/ /g, '-');
// 标题的纯文字：GitHub 取渲染后标题的文字内容，图片的替代文字不算，行内代码算。
// 公式按源码算（GitHub 上未核对；语言服务不认公式语法，也是当成普通文字算的）
const HEADING_TEXT_TOKENS = new Set(['text', 'code_inline', 'math_inline', 'math_inline_display']);
md.core.ruler.push('heading_anchors', (state) => {
  const occurrences = new Map();
  const tokens = state.tokens;
  for (let i = 0; i < tokens.length; i++) {
    if (tokens[i].type !== 'heading_open' || tokens[i].attrGet('id')) continue;
    const inline = tokens[i + 1];
    if (!inline || inline.type !== 'inline') continue;
    const plain = (inline.children || [])
      .filter((t) => HEADING_TEXT_TOKENS.has(t.type))
      .map((t) => t.content)
      .join('');
    const base = slugifyHeading(plain);
    let slug = base;
    while (occurrences.has(slug)) {
      const n = occurrences.get(base) + 1;
      occurrences.set(base, n);
      slug = `${base}-${n}`;
    }
    occurrences.set(slug, 0);
    if (slug) tokens[i].attrSet('id', HEADING_ID_PREFIX + slug);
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

function showMermaidSvg(block, svg) {
  block.innerHTML = svg;
  block.classList.add('mermaid-done');
  applyMermaidSvgSizing(block);
}

function showCachedMermaid(block, cacheKey) {
  const cached = cacheGet(mermaidCache, cacheKey);
  if (cached === undefined) return false;
  showMermaidSvg(block, cached);
  return true;
}

// 画一张图。isCurrent 判断这一轮还算不算数（见 startMermaidRender）。
// mermaid.initialize 改的是全局配置，Mermaid 画图途中还会反复读它：initialize 必须和 render 放在同一个串行任务里，
// 否则画到一半切了深浅色，排着队的图会按新主题画、却存进旧主题的缓存键，切回来就拿到颜色不对的图。
function renderSingleMermaidBlock(mermaid, block, theme, isCurrent) {
  const live = () => isCurrent() && block.isConnected;
  if (!live()) return Promise.resolve(false);
  const pending = block.querySelector('pre.mermaid-pending');
  const source = pending ? pending.textContent : (block.__source || '');
  block.__source = source;
  const cacheKey = `${theme}:${source}`;
  if (showCachedMermaid(block, cacheKey)) return Promise.resolve(true);
  return enqueueMermaidRender(async () => {
    if (!live()) return false;
    if (showCachedMermaid(block, cacheKey)) return true;
    let svg;
    try {
      mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme });
      ({ svg } = await mermaid.render('mmd-' + (mermaidSeq++), source));
    } catch (e) {
      if (!live()) return false;
      block.innerHTML = `<pre class="mermaid-error">${escapeHtml(String((e && e.message) || e))}</pre>`;
      return false;
    }
    // 按本任务的主题画的，缓存键和内容一致：这一轮已经作废也先存起来，切回这个主题时用得上
    cacheSet(mermaidCache, cacheKey, svg, MAX_MERMAID_CACHE);
    if (!live()) return false;
    showMermaidSvg(block, svg);
    return true;
  });
}

// Mermaid 的渲染按「轮」算：render() 和切换深浅色各开一轮，新的一轮开始，没画完的旧一轮就作废。
// 轮次单独计数，不动 renderGeneration：动了会打断正在进行的公式渲染、断开屏外公式的按需渲染，
// render() 也会因此提前返回、漏发 rendered。
let mermaidGeneration = 0;
let latestMermaidRun = null; // 最近一轮的 Promise，render() 等它画完再上报、收尾

function startMermaidRender(root, gen) {
  const mmdGen = ++mermaidGeneration;
  const run = renderMermaid(root, () => gen === renderGeneration && mmdGen === mermaidGeneration);
  latestMermaidRun = run;
  return run;
}

// 返回这一页的图数（上限以内）。屏外的图交给 IntersectionObserver，滚到附近再画
async function renderMermaid(root, isCurrent) {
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
  if (!isCurrent()) return blocks.length;
  const theme = isDark() ? 'dark' : 'default';

  if (blocks.length <= 4 || typeof IntersectionObserver !== 'function') {
    for (const block of blocks) {
      await renderSingleMermaidBlock(mermaid, block, theme, isCurrent);
      if (!isCurrent()) break;
    }
    return blocks.length;
  }

  const vh = window.innerHeight || 900;
  const pending = [];
  for (const block of blocks) {
    const rect = block.getBoundingClientRect();
    if (rect.top < vh * 1.6 && rect.bottom > -vh * 0.5) {
      await renderSingleMermaidBlock(mermaid, block, theme, isCurrent);
    } else {
      pending.push(block);
    }
    if (!isCurrent()) return blocks.length;
  }
  if (pending.length) {
    const observer = new IntersectionObserver((entries) => {
      if (!isCurrent()) {
        observer.disconnect();
        return;
      }
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        observer.unobserve(entry.target);
        void renderSingleMermaidBlock(mermaid, entry.target, theme, isCurrent);
      }
    }, { rootMargin: '800px 0px' });
    mermaidObserver = observer;
    for (const b of pending) observer.observe(b);
  }
  return blocks.length;
}

// 深浅色变了只重画 Mermaid：另开一轮，用新主题从视口附近画起，屏外的图滚到附近再画
const darkSchemeQuery = window.matchMedia('(prefers-color-scheme: dark)');
if (darkSchemeQuery && typeof darkSchemeQuery.addEventListener === 'function') {
  darkSchemeQuery.addEventListener('change', () => {
    const root = document.getElementById('content');
    if (root && root.querySelector('.mermaid-block')) {
      startMermaidRender(root, renderGeneration).catch(() => {});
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
let keptLine = 0;

// 接下来是页面自己滚的，不当成用户滚动报给原生端
function ignoreOwnScroll() {
  ignoreScrollUntil = performance.now() + 260;
  document.documentElement.dataset.ignoreScrollUntil = String(Date.now() + 260);
}

// line 可以带小数：12.5 表示第 12 行与下一个标记行之间的一半。
function scrollToLine(line) {
  keptLine = line;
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
  ignoreOwnScroll();
  lastReportedScrollY = targetY;
  window.scrollTo(0, targetY);
}

// 从大纲跳到的标题弹一下，照系统查找「下一个结果」的黄色气泡：放大到 1.2 倍缩回来，停半秒淡掉（编辑区用的就是系统那个）。
// 气泡是标题的副本，盖在原处，不动排版；重新渲染时跟着正文一起清掉。
function flashHeading(line) {
  const heading = lineElements().find((item) => item.line === line && /^H[1-6]$/.test(item.el.tagName))?.el;
  if (!heading || !heading.textContent.trim()) return;
  for (const old of article.querySelectorAll('.heading-flash')) old.remove();
  const bubble = heading.cloneNode(true);
  // 副本不能被当成正文里的一行，也不能抢走锚点
  for (const el of [bubble, ...bubble.querySelectorAll('*')]) {
    el.removeAttribute('data-line');
    el.removeAttribute('id');
  }
  bubble.classList.add('heading-flash');
  bubble.setAttribute('aria-hidden', 'true');
  const box = heading.getBoundingClientRect();
  bubble.style.left = `${box.left + window.scrollX}px`;
  bubble.style.top = `${box.top + window.scrollY}px`;
  bubble.style.maxWidth = `${heading.clientWidth}px`;
  // 不当正文的头一个、最后一个：样式表按它们收边距，换了会挪动正文
  if (heading.previousSibling) heading.before(bubble); else heading.after(bubble);
  const large = matchMedia('(prefers-reduced-motion: reduce)').matches ? 'none' : 'scale(1.2)';
  bubble.animate([{ transform: large }, { transform: 'none' }], { duration: 130, easing: 'ease-out' });
  bubble.animate([{ opacity: 1 }, { opacity: 0 }], { delay: 520, duration: 150, fill: 'forwards' }).onfinish = () => bubble.remove();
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

// 换了宽度留在原来那一行。转屏、拉窄拉宽、开关边栏以后换行变了，原来的滚动位置对着的就是别的段落，WebKit 不会自己挪回来。
// 平时记着顶上是哪一行，正文一换宽就滚回去。能早就早：窗口换尺寸、换留白时当场就滚，赶在系统自己挪滚动位置、发 scroll 事件之前，
// 不然挪到的地方会被当成人滚到的报上去；别的情形由 ResizeObserver 兜着，它也在上屏之前。
// 看正文那一栏的宽度，不看窗口的、也不算留白：iPad 开关边栏时网页一样宽，变的是左边的留白，窗口够宽时正文只是平移，换行不变。
// 那一栏是整数个汉字宽（extra.css），变就至少变一个字；不到一个像素的差是取整来的，不算换宽。
const article = document.getElementById('content');
const textWidth = () => {
  const style = getComputedStyle(article);
  return article.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
};
let keptWidth = null;
const isKeptWidth = (width) => keptWidth !== null && Math.abs(width - keptWidth) < 1;
let keepRaf = 0;
window.addEventListener('scroll', () => {
  if (keepRaf) return;
  keepRaf = requestAnimationFrame(() => {
    keepRaf = 0;
    // 已经换了宽度、还没滚回去：这时读到的是别的段落，不记
    if (isKeptWidth(textWidth())) keptLine = topLine();
  });
}, { passive: true });
function followWidth() {
  const width = textWidth();
  if (isKeptWidth(width)) return;
  const isFirst = keptWidth === null;
  keptWidth = width;
  if (!isFirst) scrollToLine(keptLine);
}
window.addEventListener('resize', followWidth);
new ResizeObserver(followWidth).observe(article);

// 一个汉字排下来多宽，样式表照它把正文排成网格。不等于字号，写 1em、1ic 都不准：系统字体里的汉字做得比字号窄，17px 时是 16.85。
function measureHan() {
  const context = document.createElement('canvas').getContext('2d');
  context.font = getComputedStyle(article).font;
  document.documentElement.style.setProperty('--mdmde-han-width', `${context.measureText('国').width}px`);
}
measureHan();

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

// ---- 页内锚点 ----

// 页内锚点（不带 #，可以是百分号编码）→ 目标元素，找不到返回 null。
// 先找带前缀的标题（大小写不同也算，标题的 id 全是小写），再在正文里找原样的 id、name：脚注（fn1、fnref1）
// 和原始 HTML 的锚点不加前缀。只在 #content 里面找，#content 不会命中外壳的 <article>。
function anchorTarget(rawId) {
  const root = document.getElementById('content');
  if (!root || typeof rawId !== 'string') return null;
  let id = rawId;
  try { id = decodeURIComponent(rawId); } catch (e) { /* 非法编码按原样找 */ }
  if (!id) return null;
  const inContent = (el) => (el && el !== root && root.contains(el) ? el : null);
  const heading = inContent(document.getElementById(HEADING_ID_PREFIX + id))
    || inContent(document.getElementById(HEADING_ID_PREFIX + id.toLowerCase()));
  if (heading) return heading;
  if (typeof CSS === 'undefined' || !CSS.escape) return null;
  const value = CSS.escape(id);
  return root.querySelector(`[id="${value}"]`) || root.querySelector(`[name="${value}"]`);
}

// 滚到页内锚点，目标贴到顶部避让处；behavior 原样交给 window.scrollTo，默认平滑。
// 找不到目标时，空锚点和 #top 回到页首（同浏览器的默认行为），其余不动。返回滚没滚。
function scrollToAnchor(rawId, options) {
  const behavior = (options && options.behavior) || 'smooth';
  const target = anchorTarget(rawId);
  let top = 0;
  if (target) {
    top = Math.max(0, topOf(target) - scrollAnchorOffset);
  } else {
    let id = String(rawId || '');
    try { id = decodeURIComponent(id); } catch (e) { /* 按原样比 */ }
    if (id !== '' && id.toLowerCase() !== 'top') return false;
  }
  window.scrollTo({ top, behavior });
  return true;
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
  if (href.startsWith('#')) {
    // 页内锚点（标题、脚注）：设置了 <base> 后不能交给默认行为。App 里桥接脚本（PreviewWebView 的
    // clientBridgeScript）对 # 链接只拦默认行为，解析和滚动都在这里做，两边不会抢同一段滚动
    scrollToAnchor(href.slice(1));
    return;
  }
  if (hasDirectHandler || !isInNativeWebView) {
    post({ type: 'link', href });
  }
});

// ---------- 对外接口 ----------

let renderGeneration = 0;

async function render(markdown, options) {
  const gen = ++renderGeneration;
  const t0 = performance.now();
  const root = document.getElementById('content');
  root.innerHTML = toHtml(markdown);
  const htmlMs = performance.now() - t0;
  if (options && typeof options.line === 'number') scrollToLine(options.line);
  // 字已经换上、滚到位了，公式和图在后面补。App 换文稿时等这一声再露出网页，免得闪出上一篇
  if (options && options.serial) post({ type: 'shown', serial: options.serial });

  const tMath = performance.now();
  const formulas = await renderMath(root, gen);
  if (gen !== renderGeneration) return null;
  const mathMs = performance.now() - tMath;

  const tMmd = performance.now();
  let run = startMermaidRender(root, gen);
  let diagrams = await run;
  // 画图途中切了深浅色：另开的那一轮接手，等它画完再上报和收尾（第二次 scrollToLine 要等图的高度定下来）
  while (gen === renderGeneration && latestMermaidRun !== run) {
    run = latestMermaidRun;
    diagrams = await run;
  }
  if (gen !== renderGeneration) return null;
  const mermaidMs = performance.now() - tMmd;

  const stats = {
    type: 'rendered',
    htmlMs: Math.round(htmlMs * 10) / 10,
    mathMs: Math.round(mathMs * 10) / 10,
    mermaidMs: Math.round(mermaidMs * 10) / 10,
    formulas,
    diagrams,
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
  flashHeading,
  topLine,
  // 页内锚点（不带 #）：anchorTarget 返回目标元素，scrollToAnchor 滚过去。只在 .page 世界里调得到
  anchorTarget,
  scrollToAnchor,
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
      measureHan();
      followWidth();
    }
  },
  // 顶部与底部悬浮玻璃栏穿透留白；anchorOffset 控制滚到指定源码行时的顶部避让。
  // 顶部留白变了（横幅出来、收起）：停在最顶的跟着让位，读到中间的画面不动，留白变多少就补滚多少
  // spaceAfterEnd：文末留多少空，并排时由原生给，和编辑区一样；不给就留大半页，文末的短章节也滚得到顶
  setContentInsets(top, bottom, anchorOffset, left, right, spaceAfterEnd) {
    const t = Math.max(0, Number(top) || 0);
    const previous = parseFloat(document.documentElement.style.getPropertyValue('--mdmde-top-inset'));
    const shift = window.scrollY > 0 && previous !== t ? t - previous || 0 : 0;
    const b = Math.max(0, Number(bottom) || 0);
    document.documentElement.style.setProperty('--mdmde-left-inset', `${Math.max(0, Number(left) || 0)}px`);
    document.documentElement.style.setProperty('--mdmde-right-inset', `${Math.max(0, Number(right) || 0)}px`);
    scrollAnchorOffset = Math.max(0, Number(anchorOffset !== undefined ? anchorOffset : t) || 0);
    document.documentElement.dataset.scrollAnchorOffset = String(scrollAnchorOffset);
    document.documentElement.style.setProperty('--mdmde-top-inset', `${t}px`);
    document.documentElement.style.setProperty(
      '--mdmde-bottom-inset', Number.isFinite(spaceAfterEnd) ? `${spaceAfterEnd}px` : `max(60vh, ${Math.round(b + 80)}px)`,
    );
    if (shift) {
      ignoreOwnScroll();
      window.scrollBy(0, shift);
      lastReportedScrollY = window.scrollY;
    }
    followWidth();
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
