/*!
 * SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 Mr. Drinking.
 * Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
 */
// Markdown 怎么解析，只在这里定：语法扩展、强调（emphasis.mjs）、公式、标题锚点。预览页（preview.js）和链接分析（links.mjs）用的是同一份，
// 预览里点得动的才算链接，预览里跳得到的才算锚点，不会各认各的。
import MarkdownIt from 'markdown-it';
import footnote from 'markdown-it-footnote';
import taskLists from 'markdown-it-task-lists';
import frontMatter from 'markdown-it-front-matter';
import alertsPlugin from 'markdown-it-github-alerts';
import { githubEmphasis } from './emphasis.mjs';

const pick = (m) => (m && m.default) || m;
export const escapeHtml = (s) => String(s)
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

      // 上一个没有收尾的已经往下找过这几行：不用每一行都从头找到底，不然许多个不收尾的凑在一起会慢得没有头
      const unclosed = state.unclosedMath?.[closeDelim];
      if (unclosed && startLine >= unclosed.from && startLine < unclosed.to
        && state.blkIndent === unclosed.indent && endLine === unclosed.end) return false;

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
      if (closingLineText === null) {
        state.unclosedMath ??= {};
        state.unclosedMath[closeDelim] = { from: startLine, to: nextLine, indent: state.blkIndent, end: endLine };
        return false;
      }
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
        // 后面已经没有收尾的就不找了，理由同上
        state.lastMathEnd ??= { 0x5D: src.lastIndexOf('\\]'), 0x29: src.lastIndexOf('\\)') };
        if (state.lastMathEnd[closeCode] < pos + 2) return false;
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

// ---------- 解析器 ----------

export function createMarkdown(options) {
  return new MarkdownIt({ html: true, linkify: true, ...options })
    .use(githubEmphasis)
    .use(footnote)
    .use(taskLists, { enabled: false, label: false })
    .use(frontMatter, () => {})
    .use(pick(alertsPlugin))
    .use(mathPlugin);
}

// 标题锚点，规则同 GitHub（github-slugger）：转小写；只留字母、组合附加符号、十进制数字、连接标点（如 _）、
// 连字符和 ASCII 空格（全角空格、标点、表情都去掉）；空格逐个换成连字符，不合并、不去首尾。
// 同名标题顺延 -1、-2；顺延出来的号和已有的撞了（# a、# a-1、# a）就接着往后数，保证不重复。
// id 带 user-content- 前缀（同 GitHub）：不和外壳的 <article id="content"> 撞名，也不会被 DOMPurify 当成
// DOM Clobbering 删掉（# Links、# Images、# Name 这类标题）。链接照常写不带前缀的 #slug，由 anchorTarget 解析。
export const HEADING_ID_PREFIX = 'user-content-';
const SLUG_STRIP = /[^\p{Alphabetic}\p{M}\p{Nd}\p{Pc}\- ]/gu;
const slugifyHeading = (text) => String(text || '').toLowerCase().replace(SLUG_STRIP, '').replace(/ /g, '-');
// 标题的纯文字：GitHub 取渲染后标题的文字内容，图片的替代文字不算，行内代码算。
// 公式按源码算（GitHub 上未核对）
const HEADING_TEXT_TOKENS = new Set(['text', 'code_inline', 'math_inline', 'math_inline_display']);
export function headingAnchors(md) {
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
}
