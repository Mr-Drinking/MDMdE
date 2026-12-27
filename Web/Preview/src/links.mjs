/*!
 * SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 Mr. Drinking.
 * Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
 */
// 链接分析：一篇文稿里有哪些链接、各写在哪儿，有哪些锚点可以跳到。断链检查和反向链接靠它；从大纲里删掉一节以前，也靠它核对标题。
// App 在 JSContext 里跑 dist/links.js，那里没有网页，也没有 URL、setTimeout 这些，所以这里不能用。
// 解析和预览共用 markdown.mjs。链接指向哪个文件、文件在不在，由 App 按自己的文件索引判断，这里不管。
import { createMarkdown, HEADING_ID_PREFIX, headingAnchors } from './markdown.mjs';

const md = createMarkdown();
md.use(headingAnchors);

// ---- 写在哪儿 ----
// markdown-it 的行内记号不带位置，只知道在哪几行。规则认出一个的时候，记下它从这一段内容的第几个字起、原样写的是什么。
// 内容和源码不是一个字对一个字（少了行首的缩进、引用的 >、表格里竖线前面的反斜杠），所以换算时数一数：
// 内容里它前面有几个一样的字，源码的那几行里也跳过几个。前面那几个也许在代码里、在图片里，都算数。

function rememberSource(ruleName, tokenType) {
  const rule = md.inline.ruler.__rules__.find((r) => r.name === ruleName);
  const parse = rule.fn;
  md.inline.ruler.at(ruleName, (state, silent) => {
    const at = state.pos;
    const count = state.tokens.length;
    if (!parse(state, silent)) return false;
    if (!silent) {
      const token = state.tokens.slice(count).find((t) => t.type === tokenType);
      token.meta = { ...token.meta, at, source: state.src.slice(at, state.pos) };
    }
    return true;
  }, { alt: rule.alt });
}
rememberSource('link', 'link_open');
rememberSource('autolink', 'link_open'); // <iCloud://笔记/甲.md> 指着斟酌里的
rememberSource('image', 'image');
rememberSource('html_inline', 'html_inline');
rememberSource('footnote_inline', 'footnote_ref');

// 每一段行内内容占源码的哪几行，这几行里它前面还有什么：表格里前面的单元格，提示块的标题（插件从第一段里切走的头一行）。
// 要赶在脚注挪到文末、任务列表截掉「[ ] 」以前记。
md.core.ruler.after('inline', 'source_places', (state) => {
  const notes = state.env.footnotes?.list ?? [];
  // 行内脚注 ^[…] 的字是从外面那一段切出来的，跟着那一段算。脚注里还可以有脚注，图片的说明里也可以有
  const followNotes = (children, place) => {
    for (const { type, meta, children: inner } of children) {
      if (meta?.source === undefined) continue;
      const within = { ...place, base: place.base + meta.at + 2 }; // 去掉开头的 ^[ 或 ![
      if (type === 'image') followNotes(inner, within);
      // 套着的头一个和外面的编号相同，它的字不显示（插件如此），不要绕回来
      if (type !== 'footnote_ref' || notes[meta.id].place) continue;
      notes[meta.id].place = within;
      followNotes(notes[meta.id].tokens, within);
    }
  };
  let map = [0, 0];
  let before = '';
  let title = '';
  for (const token of state.tokens) {
    if (token.map && (token.map[0] !== map[0] || token.map[1] !== map[1])) {
      map = token.map;
      before = '';
    }
    if (token.type === 'alert_open') title = `${token.meta.title}\n`;
    if (token.type !== 'inline') continue;
    before = title + before;
    title = '';
    const place = { map, text: before + token.content, base: before.length };
    token.meta = { place };
    followNotes(token.children, place);
    before = `${place.text}\n`;
  }
});

// 一样的字都在哪几处：[第几个字, 多长]。跨行的和带竖线的，源码里写得和内容里不一样，放宽了找
function* occurrences(source, text) {
  if (!/[\n|]/.test(source)) {
    for (let i = text.indexOf(source); i >= 0; i = text.indexOf(source, i + 1)) yield [i, source.length];
    return;
  }
  const lines = source.split('\n').map((line) => md.utils.escapeRE(line.replace(/^[ \t]+|[ \t]+$/g, '')).replace(/\\\|/g, '\\\\?\\|'));
  const pattern = new RegExp(lines.join('[ \\t]*\\n[ \\t>]*'), 'g');
  for (let match; (match = pattern.exec(text)); pattern.lastIndex = match.index + 1) yield [match.index, match[0].length];
}

// ---- 原始 HTML ----
// 照浏览器的分词认标签：属性之间少了空格、引号没转义，网页里照样是链接。srcset 不看。

const HTML_LINKS = new Map([
  ['a', { href: 'link' }],
  ['area', { href: 'link' }],
  ['img', { src: 'media' }],
  ['video', { src: 'media', poster: 'media' }],
  ['audio', { src: 'media' }],
  ['source', { src: 'media' }],
  ['track', { src: 'media' }],
]);
// 里面的字不当标签认的，和整个被预览过滤掉的：到收尾为止都看不见
const HTML_OPAQUE = new Set([
  'script', 'style', 'textarea', 'title', 'noscript', 'iframe', 'xmp', 'template', 'noembed', 'noframes',
]);
const HTML_OPEN = /<(?:(!--)|([!?])|([a-z][^\s/>]*))/gi;
const HTML_ATTRIBUTE = /[\s/]*([^\s/>][^\s/>=]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"'][^\s>]*)))?/y;
const HTML_CLOSE = /[\s/]*>/y;
// unescapeAll 连反斜杠转义一起解，HTML 属性里的反斜杠就是反斜杠，先写成两个
const decodeEntities = (value) => (value.includes('&') ? md.utils.unescapeAll(value.replace(/\\/g, '\\\\')) : value);

// 返回 { links, anchors, headings }。行号从 0 数；start、length 按 UTF-16 数，和 NSString 一致。正文的换行必须已经是 LF。
//   links：href 是预览里 <a href>、<img src> 的那个值；kind 是 link（点得开的）或 media（图片、音视频）。没有尖括号、自动识别的网址不列，它们总是外部的
//   anchors：id 是链接里 # 后面写的（标题的不带 user-content- 前缀）；kind 是 heading（标题），或者 id、name（HTML 里写的）。
//            脚注的 fn1、fnref1 不列：那是预览自己起的名字，GitHub 上叫别的
//   headings：预览里显示出来的每个标题在哪一行，没有字的也算；isNested 是套在列表、引用、脚注里面
function analyze(text) {
  const markdown = text.replace(/\0/g, '\uFFFD'); // 和 markdown-it 一样换掉，位置才对得上
  const env = {};
  const tokens = md.parse(markdown, env);
  const links = [];
  const anchors = [];
  const headings = [];

  const lineStarts = [0];
  for (let i = markdown.indexOf('\n'); i >= 0; i = markdown.indexOf('\n', i + 1)) lineStarts.push(i + 1);
  const startOfLine = (line) => (line < lineStarts.length ? lineStarts[line] : markdown.length);
  const lineOf = (offset) => {
    let low = 0;
    let high = lineStarts.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >> 1;
      if (lineStarts[middle] <= offset) low = middle; else high = middle - 1;
    }
    return low;
  };

  // 正在看的这一块：源码从 from 到 end，内容是 content。内容的第 seen 个字对着源码的 from，前面的都数过了
  let from = 0;
  let end = 0;
  let content = '';
  let seen = 0;
  const enter = (map, inner) => {
    from = startOfLine(map[0]);
    end = startOfLine(map[1]);
    content = inner;
    seen = 0;
  };
  const locate = (source, at) => {
    let before = 0;
    for (const [i] of occurrences(source, content.slice(seen))) {
      if (seen + i >= at) break;
      before += 1;
    }
    for (const [i, length] of occurrences(source, markdown.slice(from, end))) {
      if (before-- > 0) continue;
      from += i;
      seen = at;
      return { line: lineOf(from), start: from, length };
    }
    return { line: lineOf(from), start: from, length: 0 };
  };

  // 注释和 HTML_OPAQUE 里面的看不见，直到遇上这个收尾。一条注释中间有空行就分在几个记号里，所以跨着记号带下去
  let hiddenUntil = null;
  // <noscript> 没有收尾的，浏览器只藏到外层标签为止，当它没有；别的一直藏到文末
  let closesNoscript = null;
  const noscriptCloses = () => (closesNoscript ??= /<\/noscript/i.test(markdown));
  const readHTML = (html, base) => {
    let i = 0;
    for (;;) {
      if (hiddenUntil) {
        hiddenUntil.lastIndex = i;
        if (!hiddenUntil.test(html)) return;
        i = hiddenUntil.lastIndex;
        hiddenUntil = null;
      }
      HTML_OPEN.lastIndex = i;
      const open = HTML_OPEN.exec(html);
      if (!open) return;
      const [, comment, declaration, rawName] = open;
      if (comment) {
        hiddenUntil = /--!?>/g;
        i = open.index + '<!'.length;
        continue;
      }
      if (declaration) { // <!…>、<?…>，浏览器也当注释，到头一个 > 为止
        i = html.indexOf('>', open.index);
        if (i < 0) return;
        continue;
      }
      HTML_ATTRIBUTE.lastIndex = HTML_CLOSE.lastIndex = HTML_OPEN.lastIndex;
      const attributes = new Map();
      for (let match; (match = HTML_ATTRIBUTE.exec(html)); HTML_CLOSE.lastIndex = HTML_ATTRIBUTE.lastIndex) {
        const attribute = match[1].toLowerCase();
        // 写了两遍的，浏览器只认头一个
        if (!attributes.has(attribute)) attributes.set(attribute, match[2] ?? match[3] ?? match[4] ?? '');
      }
      if (!HTML_CLOSE.test(html)) return;
      i = HTML_CLOSE.lastIndex;

      const name = rawName.toLowerCase();
      const kinds = HTML_LINKS.get(name) ?? {};
      let place = null;
      for (const [attribute, value] of attributes) {
        const kind = Object.hasOwn(kinds, attribute) ? kinds[attribute] : null;
        if (!kind && !(value && (attribute === 'id' || attribute === 'name'))) continue;
        place ??= locate(html.slice(open.index, i), base + open.index);
        if (kind) links.push({ href: decodeEntities(value).trim(), kind, ...place });
        else anchors.push({ id: decodeEntities(value), kind: attribute, line: place.line });
      }
      if (HTML_OPAQUE.has(name) && (name !== 'noscript' || noscriptCloses())) {
        hiddenUntil = new RegExp(`</${name}(?=[\\s/>])`, 'gi');
      }
    }
  };

  let footnote = null;
  for (const token of tokens) {
    if (token.type === 'footnote_open') footnote = env.footnotes.list[token.meta.id];
    if (token.type === 'alert_open') {
      enter(token.map, token.meta.title);
      readHTML(token.meta.title, 0);
    }
    if (token.type === 'html_block') {
      enter(token.map, token.content);
      readHTML(token.content, 0);
    }
    if (token.type === 'heading_open' && !hiddenUntil) {
      headings.push({ line: token.map[0], isNested: token.level > 0 });
      const id = token.attrGet('id');
      if (id) anchors.push({ id: id.slice(HEADING_ID_PREFIX.length), kind: 'heading', line: token.map[0] });
    }
    if (token.type !== 'inline') continue;
    const place = token.meta?.place ?? footnote.place;
    enter(place.map, place.text);
    for (const child of token.children) {
      // 没有记下原文的是自动识别的网址，和插件自己加的（任务列表的复选框）
      const { source, at } = child.meta ?? {};
      if (source === undefined) continue;
      if (child.type === 'html_inline') readHTML(source, place.base + at);
      else if (hiddenUntil) continue;
      else if (child.type === 'link_open') links.push({ href: child.attrGet('href'), kind: 'link', ...locate(source, place.base + at) });
      else if (child.type === 'image') links.push({ href: child.attrGet('src'), kind: 'media', ...locate(source, place.base + at) });
    }
  }
  links.sort((a, b) => a.start - b.start);
  return { links, anchors, headings };
}

// md、createMarkdown 只给 MarkdownCore 的测试用。编辑区的块级解析（BlockParser.swift）是照 md 移植的，拿它的结果逐块对（BlockParityTests）；
// 格式栏的结果还要拿另建的一份，换回 markdown-it 原来的强调规则来对（FormatBarParityTests）
globalThis.MDLinks = { analyze: (markdown) => JSON.stringify(analyze(markdown)), md, createMarkdown };
