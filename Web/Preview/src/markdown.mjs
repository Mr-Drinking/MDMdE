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
import alertsPlugin from 'markdown-it-github-alerts';
import { bareLinks } from './bare-links.mjs';
import { githubEmphasis } from './emphasis.mjs';

const pick = (m) => (m && m.default) || m;
export const escapeHtml = (s) => String(s)
  .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

// ---------- YAML 头 ----------

// 只认已经收尾的：头一行正好是 `---`，下面有一行正好是 `---` 或 `...`，都不缩进，后面可以有空格和 Tab。没有收尾的 `---` 是分隔线。
// 编辑区照同一条认（MarkdownCore 的 BlockParser），改一边就改另一边。
// 不用 markdown-it-front-matter：没有收尾的它一直算到文末，整篇正文都没了；`----`、`--- 甲` 它也当成开头。
function frontMatterPlugin(md) {
  md.block.ruler.before('table', 'front_matter', (state, startLine, endLine, silent) => {
    const isFence = (line, pattern) => pattern.test(state.src.slice(state.bMarks[line], state.eMarks[line]));
    if (startLine !== 0 || state.bMarks[0] + state.tShift[0] !== 0 || !isFence(0, /^---[ \t]*$/)) return false;
    let nextLine = 1;
    while (nextLine < endLine && !isFence(nextLine, /^(---|\.\.\.)[ \t]*$/)) nextLine++;
    if (nextLine >= endLine) return false;
    if (silent) return true;

    const token = state.push('front_matter', '', 0);
    token.hidden = true;
    token.meta = state.getLines(1, nextLine, 0, false);
    token.map = [0, nextLine + 1];
    state.line = nextLine + 1;
    return true;
  });
}

// ---------- 数学公式解析插件（与 GitHub / Obsidian / LaTeX 高度兼容，交由 MathJax 渲染） ----------

const isWs = (code) => code === 0x20 || code === 0x09 || code === 0x0A || code === 0x0D;
const isDigit = (code) => code >= 0x30 && code <= 0x39;
// 从 from 起头一个没被反斜杠转义的 delim，没有是 -1。反斜杠连着后面那个字一起跳过，`\\` 后面的不算转义；delim 自己可以是反斜杠开头的。
const indexOfUnescaped = (str, delim, from) => {
  for (let i = from; i < str.length; i++) {
    if (str.startsWith(delim, i)) return i;
    if (str.charCodeAt(i) === 0x5C) i++;
  }
  return -1;
};

export const BARE_MATH_ENVS = new Set([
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

    // 往下找过收尾、没有找到能用的，记住找过哪几行：里面同样的开头不用各自从头找到底，不然许多个不收尾的凑在一起会慢得没有头
    const hasFailed = (closer) => {
      const failed = state.failedMath?.[closer];
      return failed && startLine >= failed.from && startLine < failed.to && state.blkIndent === failed.indent && endLine === failed.end;
    };
    const rememberFailure = (closer, nextLine) => {
      (state.failedMath ??= {})[closer] = { from: startLine, to: nextLine, indent: state.blkIndent, end: endLine };
    };

    // 1. $$ ... $$ 与 \[ ... \]（支持单行、多行、紧接正文段落且无需前面空行）。
    // 往下找头一个没转义的收尾，它后面到行尾没有别的字才独占几行；还有字的（`$$a$$ 是甲`）整行交给行内。
    // 不能只看行尾是不是收尾：前面收过又接着写字的，会一直吞到下一个恰好在行尾的收尾，中间的正文都没了
    const openDelim = firstLine.startsWith('$$') ? '$$' : firstLine.startsWith('\\[') ? '\\[' : null;
    if (openDelim) {
      const closeDelim = openDelim === '$$' ? '$$' : '\\]';
      if (closeDelim === openDelim && state.mathClosers?.has(startLine)) return false;
      if (hasFailed(closeDelim)) return false;

      let nextLine = startLine;
      let closePos = -1;
      let lineStr = '';
      for (; nextLine < endLine; nextLine++) {
        if (nextLine > startLine && state.sCount[nextLine] < state.blkIndent) break;
        lineStr = state.src.slice(state.bMarks[nextLine] + state.tShift[nextLine], state.eMarks[nextLine]);
        closePos = indexOfUnescaped(lineStr, closeDelim, nextLine === startLine ? openDelim.length : 0);
        if (closePos >= 0) break;
      }
      const isOneLine = nextLine === startLine;
      const inner = closePos < 0 ? '' : lineStr.slice(isOneLine ? openDelim.length : 0, closePos);
      if (closePos < 0 || lineStr.slice(closePos + closeDelim.length).trim() || (isOneLine && !inner.trim())) {
        // `$$` 两头一样：放在行首的收尾是上面那个的，不能又当成新的开头。单独记着，同一行会被反复问，不能让后来的盖掉
        if (closePos === 0 && closeDelim === openDelim) (state.mathClosers ??= new Set()).add(nextLine);
        rememberFailure(closeDelim, nextLine);
        return false;
      }
      if (silent) return true;

      const bodyLines = isOneLine ? [] : [firstLine.slice(openDelim.length)];
      if (nextLine > startLine + 1) {
        bodyLines.push(state.getLines(startLine + 1, nextLine, state.blkIndent, false));
      }
      bodyLines.push(inner);

      const token = state.push('math_block', 'div', 0);
      token.block = true;
      token.content = bodyLines.filter((line) => line.trim()).join('\n').trim();
      token.map = [startLine, nextLine + 1];
      token.markup = openDelim;
      state.line = nextLine + 1;
      return true;
    }

    // 2. 裸 LaTeX 数学环境 \begin{align} ... \end{align}
    const envMatch = firstLine.match(/^\\begin\{([A-Za-z*]+)\}/);
    if (envMatch && BARE_MATH_ENVS.has(envMatch[1])) {
      const endTag = `\\end{${envMatch[1]}}`;
      if (hasFailed(endTag)) return false;
      let nextLine = startLine;
      let found = false;
      for (; nextLine < endLine; nextLine++) {
        if (nextLine > startLine && state.sCount[nextLine] < state.blkIndent) break;
        found = state.src.slice(state.bMarks[nextLine] + state.tShift[nextLine], state.eMarks[nextLine]).includes(endTag);
        if (found) break;
      }
      if (!found) {
        rememberFailure(endTag, nextLine);
        return false;
      }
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

// ---------- 斟酌自己的地址 ----------

// 写全的路径和设置（iCloud://笔记/甲.md、Settings://附件），只在斟酌里点得开。大小写写错、少了斜杠的也算：点了由 App 说出正确的写法。
// 两个冒号的不算，说不出该怎么写。
export const APP_ADDRESS = /^(?:local|icloud|external|settings):(?!:)/i;

// 冒号后面没有斜杠的 <…>，除了打得开的那几种，都是没加反引号的代码：<local:MyControl/>、Vec<settings::Config>。
// 不当链接，只去掉两头的尖括号，里面照原样，同 GitHub。编辑区的 InlineParser（parseAngleAutolink）是同一条，改一边就改另一边。
const ANGLED_CODE = /<(?!(?:https?|mailto|tel|sms):)[a-z][a-z0-9+.-]{1,31}:(?![/／])[^<>\x00-\x20]*>/iy;
function angledCode(md) {
  md.inline.ruler.before('autolink', 'angled_code', (state, silent) => {
    ANGLED_CODE.lastIndex = state.pos;
    const markup = ANGLED_CODE.exec(state.src)?.[0];
    if (!markup || state.pos + markup.length > state.posMax) return false;
    if (!silent) {
      // 和转义过的字同一种记号，里面的 a.com 不会再当成网址
      const token = state.push('text_special', '', 0);
      token.content = markup.slice(1, -1);
      token.markup = markup;
      token.info = 'angled_code';
    }
    state.pos += markup.length;
    return true;
  });
}

// 相对地址，头一级的名字里有冒号：12:30.md。协议要字母打头，这不是协议，markdown-it 却当成协议
const COLON_NAME = /^[0-9+.-][a-z0-9+.-]*:/i;

// 冒号后面是文件夹名、文件名，不是网址的主机名。markdown-it 照网址拆开再拼，会丢掉名字开头的 @ 和整个括着的方括号，指到别的文件去：
// 这几种不拆，只做百分号编码。两头的空白（尖括号里写的，全角空格）去掉，和别的地址一样
function appAddresses(md) {
  const { mdurl } = md.utils.lib;
  const { normalizeLink, normalizeLinkText } = md;
  const isPath = (url) => APP_ADDRESS.test(url) || COLON_NAME.test(url);
  md.normalizeLink = (url) => (isPath(url.trim()) ? mdurl.encode(url.trim()) : normalizeLink.call(md, url));
  md.normalizeLinkText = (url) => (APP_ADDRESS.test(url)
    ? mdurl.decode(url, `${mdurl.decode.defaultChars}%`) : normalizeLinkText.call(md, url));
}

// ---------- 解析器 ----------

export function createMarkdown(options) {
  return new MarkdownIt({ html: true, linkify: true, ...options })
    .use(githubEmphasis)
    .use(bareLinks)
    .use(footnote)
    .use(taskLists, { enabled: false, label: false })
    .use(frontMatterPlugin)
    .use(pick(alertsPlugin))
    .use(mathPlugin)
    .use(appAddresses)
    .use(angledCode);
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
